import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import zlib from 'node:zlib';

const root = path.resolve(import.meta.dirname, '..', '..');
const bridgeSource = fs.readFileSync(
  path.join(root, 'web/tinyasr/mneme_tinyasr_bridge.js'),
  'utf8',
);
const workerSource = fs.readFileSync(
  path.join(root, 'web/tinyasr/mneme_tinyasr_worker.js'),
  'utf8',
);

function createMockWasm({ throwOnPush = false } = {}) {
  const buffer = new ArrayBuffer(1024 * 1024);
  let heapPtr = 64;
  const encoder = new TextEncoder();
  const decoder = new TextDecoder();

  const allocs = new Map();
  const sessions = new Map();
  let nextSessionPtr = 100;
  let loadCalls = 0;
  const sessionNewCalls = [];
  const contextCalls = [];
  const freedSessions = [];
  const fetchedUrls = [];
  const wasmUrls = [];

  function alloc(size) {
    const aligned = (size + 7) & ~7;
    const ptr = heapPtr;
    heapPtr += Math.max(8, aligned);
    allocs.set(ptr, size);
    return ptr;
  }

  function dealloc(ptr) {
    allocs.delete(ptr);
  }

  function writeCString(str) {
    const bytes = encoder.encode(str + '\0');
    const ptr = alloc(bytes.length);
    new Uint8Array(buffer).set(bytes, ptr);
    return ptr;
  }

  function readCString(ptr) {
    if (!ptr) return null;
    const m = new Uint8Array(buffer);
    let end = ptr;
    while (m[end]) end++;
    return decoder.decode(m.subarray(ptr, end));
  }

  const exports = {
    memory: { buffer },
    tinyasr_alloc: alloc,
    tinyasr_dealloc: dealloc,
    tinyasr_clock: () => 42,
    tinyasr_load(modelPtr, modelLen, vadPtr, vadLen) {
      loadCalls++;
      const modelText = decoder.decode(
        new Uint8Array(buffer, modelPtr, modelLen),
      );
      const vadText = decoder.decode(new Uint8Array(buffer, vadPtr, vadLen));
      assert.equal(modelText, 'MODEL_BYTES');
      assert.equal(vadText, 'VAD_BYTES');
      return 7;
    },
    tinyasr_free() {},
    tinyasr_session_new(modelsPtr, langsPtr, startLangPtr, clockFn, beam, flags) {
      const ptr = nextSessionPtr++;
      const call = {
        ptr,
        modelsPtr,
        langs: readCString(langsPtr),
        startLang: readCString(startLangPtr),
        clockFn,
        beam,
        flags,
      };
      sessionNewCalls.push(call);
      sessions.set(ptr, { pushes: 0, freed: false });
      return ptr;
    },
    tinyasr_session_set_context(ptr, titlePtr, textPtr, vocabPtr, score) {
      contextCalls.push({
        ptr,
        title: readCString(titlePtr),
        text: readCString(textPtr),
        vocab: readCString(vocabPtr),
        score,
      });
    },
    tinyasr_session_push(ptr, pcmPtr, nSamples) {
      if (throwOnPush) {
        throw new Error('push failed');
      }
      const s = sessions.get(ptr);
      if (!s || s.freed) throw new Error('use after free');
      s.pushes++;
      if (s.pushes === 1) {
        return writeCString(
          JSON.stringify([
            {
              type: 'partial',
              open: [{ text: 'hello' }],
              tail: [{ text: 'world' }],
            },
          ]),
        );
      }
      if (s.pushes === 2) {
        return writeCString(
          JSON.stringify([
            {
              type: 'commit',
              words: [
                { text: 'hello' },
                { text: ',', join: true },
                { text: 'world' },
              ],
            },
          ]),
        );
      }
      return writeCString(
        JSON.stringify([
          {
            type: 'replace',
            words: [
              { text: 'final' },
              { text: 'take' },
              { text: String(nSamples) },
            ],
          },
        ]),
      );
    },
    tinyasr_session_finish(ptr) {
      const s = sessions.get(ptr);
      if (!s || s.freed) throw new Error('use after free');
      return writeCString(
        JSON.stringify([
          {
            type: 'commit',
            words: [{ text: 'done', join: false }],
          },
        ]),
      );
    },
    tinyasr_session_free(ptr) {
      const s = sessions.get(ptr);
      if (s && !s.freed) {
        s.freed = true;
        freedSessions.push(ptr);
      }
    },
  };

  return {
    exports,
    getLoadCalls: () => loadCalls,
    sessionNewCalls,
    contextCalls,
    freedSessions,
    fetchedUrls,
    wasmUrls,
  };
}

function createHarness({ throwOnPush = false } = {}) {
  const mock = createMockWasm({ throwOnPush });
  const gzModel = zlib.gzipSync(Buffer.from('MODEL_BYTES'));
  const gzVad = zlib.gzipSync(Buffer.from('VAD_BYTES'));

  let workerInstance = null;
  const workerGlobal = {
    console,
    Promise,
    Map,
    Uint8Array,
    Float32Array,
    ArrayBuffer,
    URL,
    TextEncoder,
    TextDecoder,
    Response,
    DecompressionStream,
    performance,
    setTimeout,
    clearTimeout,
    WebAssembly: {
      instantiate: async (bytes, imports) => {
        assert.equal(typeof imports.env.now, 'function');
        mock.wasmUrls.push(bytes.length);
        return { instance: { exports: mock.exports } };
      },
    },
    fetch: async (url) => {
      mock.fetchedUrls.push(url);
      if (url.endsWith('tinyasr.wasm')) {
        return new Response(new Uint8Array([0, 97, 115, 109]), { status: 200 });
      }
      if (url.endsWith('en-ru-uk.tzf.gz')) {
        return new Response(gzModel, { status: 200 });
      }
      if (url.endsWith('silero_vad.onnx.gz')) {
        return new Response(gzVad, { status: 200 });
      }
      return new Response('not found', { status: 404 });
    },
    postMessage(msg) {
      queueMicrotask(() => {
        if (workerInstance && workerInstance.onmessage) {
          workerInstance.onmessage({ data: msg });
        }
      });
    },
  };
  workerGlobal.self = workerGlobal;
  vm.runInNewContext(workerSource, workerGlobal);

  class FakeWorker {
    constructor(url) {
      workerInstance = this;
      this.url = url;
      this.onmessage = null;
      this.onerror = null;
    }
    postMessage(msg) {
      queueMicrotask(() => {
        if (workerGlobal.onmessage) {
          workerGlobal.onmessage({ data: msg });
        }
      });
    }
  }

  const mainGlobal = {
    console,
    Promise,
    Map,
    Float32Array,
    URL,
    WebAssembly: {},
    Worker: FakeWorker,
    document: { baseURI: 'https://mneme.test/main/' },
  };
  mainGlobal.window = mainGlobal;
  vm.runInNewContext(bridgeSource, mainGlobal);

  const config = JSON.stringify({
    wasmBaseUrl: 'tinyasr/',
    modelId: 'tinyasr-en-ru-uk',
    modelUrl: 'https://raw.test/en-ru-uk.tzf.gz',
    vadUrl: 'https://raw.test/silero_vad.onnx.gz',
    language: 'ru',
    contextTitle: 'Poem Title',
    contextText: 'expected text line',
    vocabulary: ['alpha', 'beta'],
  });

  return {
    bridge: mainGlobal.MnemeTinyAsr,
    config,
    mock,
    triggerWorkerError(message) {
      if (workerInstance && workerInstance.onerror) {
        workerInstance.onerror({ message });
      }
    },
  };
}

test('isAvailable checks Worker and WebAssembly', () => {
  const { bridge } = createHarness();
  assert.equal(bridge.isAvailable(), true);
});

test('prepare, begin (beam=0), context biasing, events, finalize, and dispose', async () => {
  const { bridge, config, mock } = createHarness();
  const progressEvents = [];

  const s1 = await bridge.prepare(config, (raw) => {
    progressEvents.push(JSON.parse(raw));
  });
  assert.equal(mock.getLoadCalls(), 1);
  assert.equal(
    mock.fetchedUrls[0],
    'https://mneme.test/main/tinyasr/tinyasr.wasm',
  );
  assert.ok(
    progressEvents.some((e) => e.stage === 'downloading' && e.totalBytes > 0),
    `expected downloading event, got ${JSON.stringify(progressEvents)}`,
  );
  assert.ok(
    progressEvents.some((e) => e.stage === 'loading'),
    `expected loading event, got ${JSON.stringify(progressEvents)}`,
  );

  bridge.begin(s1);
  bridge.feed(s1, new Float32Array(1600));
  await new Promise((r) => setTimeout(r, 10));
  assert.equal(bridge.getText(s1), 'hello world');

  bridge.setContext(
    s1,
    JSON.stringify({
      title: 'Updated Title',
      text: 'updated line',
      vocabulary: ['gamma'],
    }),
  );
  bridge.feed(s1, new Float32Array(1600));
  await new Promise((r) => setTimeout(r, 10));
  assert.equal(bridge.getText(s1), 'hello, world');

  bridge.feed(s1, new Float32Array(800));
  await new Promise((r) => setTimeout(r, 10));
  assert.equal(bridge.getText(s1), 'final take 800');

  const finalText = await bridge.finalize(s1);
  bridge.dispose(s1);

  assert.equal(finalText, 'final take 800 done');
  assert.equal(mock.sessionNewCalls.length, 1);
  assert.equal(mock.sessionNewCalls[0].beam, 0);
  assert.equal(mock.sessionNewCalls[0].langs, 'ru');
  assert.equal(mock.sessionNewCalls[0].startLang, 'ru');
  assert.deepEqual(mock.contextCalls, [
    {
      ptr: 100,
      title: 'Poem Title',
      text: 'expected text line',
      vocab: null,
      score: 0,
    },
    {
      ptr: 100,
      title: 'Updated Title',
      text: 'updated line',
      vocab: null,
      score: 0,
    },
  ]);
  assert.deepEqual(mock.freedSessions, [100]);
});

test('vocabulary falls back into description and clears when both empty', async () => {
  const { bridge, mock } = createHarness();
  const vocabOnlyConfig = JSON.stringify({
    wasmBaseUrl: 'tinyasr/',
    modelId: 'tinyasr-en-ru-uk',
    modelUrl: 'https://raw.test/en-ru-uk.tzf.gz',
    vadUrl: 'https://raw.test/silero_vad.onnx.gz',
    language: 'ru',
    vocabulary: ['  чудное ', '', ' мгновенье '],
  });

  const s = await bridge.prepare(vocabOnlyConfig);
  bridge.begin(s);
  bridge.setContext(
    s,
    JSON.stringify({ title: '  ', description: '', caption: '', score: 0 }),
  );
  await new Promise((r) => setTimeout(r, 10));
  await bridge.finalize(s);
  bridge.dispose(s);

  assert.deepEqual(mock.contextCalls, [
    {
      ptr: 100,
      title: null,
      text: 'чудное мгновенье',
      vocab: null,
      score: 0,
    },
    {
      ptr: 100,
      title: null,
      text: null,
      vocab: null,
      score: 0,
    },
  ]);
});

test('setCallbacks pushes transcripts and async feed/worker errors', async () => {
  const okHarness = createHarness();
  const transcripts = [];
  const errors = [];
  const s1 = await okHarness.bridge.prepare(okHarness.config);
  okHarness.bridge.setCallbacks(
    s1,
    (t) => transcripts.push(t),
    (e) => errors.push(e),
  );
  okHarness.bridge.begin(s1);
  okHarness.bridge.feed(s1, new Float32Array(1600));
  await new Promise((r) => setTimeout(r, 10));
  assert.deepEqual(transcripts, ['hello world']);
  assert.deepEqual(errors, []);

  okHarness.triggerWorkerError('tinyasr crashed');
  assert.deepEqual(errors, ['tinyasr crashed']);
  assert.throws(() => okHarness.bridge.feed(s1, new Float32Array(16)), /tinyasr crashed/);

  const errHarness = createHarness({ throwOnPush: true });
  const pushErrors = [];
  const s2 = await errHarness.bridge.prepare(errHarness.config);
  errHarness.bridge.setCallbacks(
    s2,
    () => {},
    (e) => pushErrors.push(e),
  );
  errHarness.bridge.begin(s2);
  errHarness.bridge.feed(s2, new Float32Array(1600));
  await new Promise((r) => setTimeout(r, 10));
  assert.deepEqual(pushErrors, ['push failed']);
  assert.throws(() => errHarness.bridge.feed(s2, new Float32Array(16)), /push failed/);
});

test('late dispose from take 1 never frees take 2 session and models are cached', async () => {
  const { bridge, config, mock } = createHarness();

  const s1 = await bridge.prepare(config);
  bridge.begin(s1);

  const s2 = await bridge.prepare(config);
  assert.equal(mock.getLoadCalls(), 1);
  bridge.begin(s2);
  bridge.dispose(s1);
  bridge.feed(s1, new Float32Array(1600));
  bridge.feed(s2, new Float32Array(1600));
  await new Promise((r) => setTimeout(r, 10));

  assert.equal(bridge.getText(s2), 'hello world');
  const t2 = await bridge.finalize(s2);
  assert.equal(t2, 'done');
  assert.deepEqual(mock.freedSessions, [100, 101]);
});

test('worker error rejects prepare promise', async () => {
  const { bridge } = createHarness();
  const badConfig = JSON.stringify({
    wasmBaseUrl: 'tinyasr/',
    modelId: 'missing',
    modelUrl: 'https://raw.test/missing.tzf.gz',
    vadUrl: 'https://raw.test/silero_vad.onnx.gz',
    language: 'en',
  });
  await assert.rejects(() => bridge.prepare(badConfig), /HTTP 404/);
});

const realWasmPath = path.join(root, 'third_party/tinyasr/web/tinyasr.wasm');
test(
  'real tinyasr.wasm instantiates with env.now and exports context API',
  { skip: !fs.existsSync(realWasmPath) },
  async () => {
    const bytes = fs.readFileSync(realWasmPath);
    const { instance } = await WebAssembly.instantiate(bytes, {
      env: { now: () => 0 },
    });
    const ex = instance.exports;
    for (const sym of [
      'memory',
      'tinyasr_version',
      'tinyasr_alloc',
      'tinyasr_dealloc',
      'tinyasr_clock',
      'tinyasr_load',
      'tinyasr_free',
      'tinyasr_session_new',
      'tinyasr_session_set_context',
      'tinyasr_session_push',
      'tinyasr_session_finish',
      'tinyasr_session_free',
    ]) {
      assert.ok(sym in ex, `missing export ${sym}`);
    }
    assert.ok(ex.tinyasr_version() > 0);
  },
);
