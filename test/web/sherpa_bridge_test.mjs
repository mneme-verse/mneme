import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';

const root = path.resolve(import.meta.dirname, '..', '..');
const bridgeSource = fs.readFileSync(
  path.join(root, 'web/sherpa/mneme_sherpa_bridge.js'),
  'utf8',
);
const workerSource = fs.readFileSync(
  path.join(root, 'web/sherpa/mneme_sherpa_worker.js'),
  'utf8',
);

/**
 * Loads mneme_sherpa_bridge.js and mneme_sherpa_worker.js inside isolated VM
 * sandboxes connected via an in-memory MessageChannel, with a controllable
 * mock sherpa-onnx WASM recognizer.
 */
function createHarness({ prepareDelayMs = 0 } = {}) {
  const createdStreams = [];
  const freedStreams = [];
  let streamSeq = 0;

  // Worker sandbox
  const workerGlobal = {
    console,
    Promise,
    Uint8Array,
    Float32Array,
    URL,
    setTimeout,
    clearTimeout,
    importScripts: () => {},
    fetch: async () => ({
      ok: true,
      clone() {
        return this;
      },
      arrayBuffer: async () => new ArrayBuffer(8),
    }),
    createSherpaOnnxAsrModule: async () => {
      if (prepareDelayMs > 0) {
        await new Promise((r) => setTimeout(r, prepareDelayMs));
      }
      return {
        FS: {
          mkdir: () => {},
          writeFile: () => {},
        },
      };
    },
    createOnlineRecognizer: () => ({
      createStream() {
        const s = {
          id: ++streamSeq,
          chunks: [],
          freed: false,
          finished: false,
          acceptWaveform(_sr, samples) {
            if (this.freed) throw new Error('use after free');
            this.chunks.push(samples.length);
          },
          inputFinished() {
            if (this.freed) throw new Error('use after free');
            this.finished = true;
          },
          free() {
            if (!this.freed) {
              this.freed = true;
              freedStreams.push(this.id);
            }
          },
        };
        createdStreams.push(s);
        return s;
      },
      isReady: () => false,
      decode: () => {},
      getResult(s) {
        return { text: `stream-${s.id}-chunks-${s.chunks.length}` };
      },
      free: () => {},
    }),
    OfflineRecognizer: class MockOfflineRecognizer {
      constructor(cfg) {
        this.cfg = cfg;
      }
      createStream() {
        const s = {
          id: ++streamSeq,
          totalSamples: 0,
          freed: false,
          acceptWaveform(_sr, samples) {
            if (this.freed) throw new Error('use after free');
            this.totalSamples += samples.length;
          },
          free() {
            if (!this.freed) {
              this.freed = true;
              freedStreams.push(this.id);
            }
          },
        };
        createdStreams.push(s);
        return s;
      }
      decode() {}
      getResult(s) {
        return {
          text: `offline-${s.id}-dim${this.cfg.featConfig.featureDim}-samples-${s.totalSamples}`,
        };
      }
      free() {}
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

  let workerInstance = null;
  class FakeWorker {
    constructor() {
      workerInstance = this;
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

  // Main-thread sandbox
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
    wasmBaseUrl: 'sherpa/',
    modelId: 'test-model',
    language: 'en',
    mode: 'online',
    featureDim: 80,
    encoderUrl: 'https://r2.test/encoder.onnx',
    decoderUrl: 'https://r2.test/decoder.onnx',
    joinerUrl: 'https://r2.test/joiner.onnx',
    tokensUrl: 'https://r2.test/tokens.txt',
  });

  const offlineConfig = JSON.stringify({
    wasmBaseUrl: 'sherpa/',
    modelId: 'sherpa-onnx-nemo-transducer-punct-giga-am-v4-ru-en-2026-11-28',
    language: 'ru',
    mode: 'offline',
    modelType: 'nemo_transducer',
    featureDim: 64,
    encoderUrl: 'https://r2.test/encoder.int8.onnx',
    decoderUrl: 'https://r2.test/decoder.onnx',
    joinerUrl: 'https://r2.test/joiner.onnx',
    tokensUrl: 'https://r2.test/tokens.txt',
  });

  return {
    bridge: mainGlobal.MnemeSherpaAsr,
    config,
    offlineConfig,
    createdStreams,
    freedStreams,
  };
}

test('two consecutive takes both transcribe cleanly', async () => {
  const { bridge, config, createdStreams, freedStreams } = createHarness();

  const s1 = await bridge.prepare(config);
  bridge.begin(s1);
  bridge.feed(s1, new Float32Array(1600));
  bridge.feed(s1, new Float32Array(1600));
  const t1 = await bridge.finalize(s1);
  bridge.dispose(s1);

  const s2 = await bridge.prepare(config);
  bridge.begin(s2);
  bridge.feed(s2, new Float32Array(1600));
  bridge.feed(s2, new Float32Array(1600));
  bridge.feed(s2, new Float32Array(1600));
  const t2 = await bridge.finalize(s2);
  bridge.dispose(s2);

  assert.equal(t1, 'stream-1-chunks-3'); // 2 audio chunks + 1 trailing silence
  assert.equal(t2, 'stream-2-chunks-4'); // 3 audio chunks + 1 trailing silence
  assert.equal(createdStreams.length, 2);
  assert.deepEqual(freedStreams, [1, 2]);
});

test('late dispose from take 1 never frees take 2 stream', async () => {
  const { bridge, config } = createHarness();

  const s1 = await bridge.prepare(config);
  bridge.begin(s1);
  bridge.feed(s1, new Float32Array(1600));

  // Take 2 starts before take 1 dispose arrives
  const s2 = await bridge.prepare(config);
  bridge.begin(s2);
  // Stale dispose & feed from s1 arrive after s2 began
  bridge.dispose(s1);
  bridge.feed(s1, new Float32Array(1600));

  // Take 2 continues feeding and finalizing cleanly
  bridge.feed(s2, new Float32Array(1600));
  bridge.feed(s2, new Float32Array(1600));
  const t2 = await bridge.finalize(s2);

  assert.equal(t2, 'stream-2-chunks-3');
});

test('async prepare serializes cleanly before begin and feed', async () => {
  const { bridge, config } = createHarness({ prepareDelayMs: 25 });

  const s1 = await bridge.prepare(config);
  bridge.begin(s1);
  bridge.feed(s1, new Float32Array(800));
  const t1 = await bridge.finalize(s1);
  assert.equal(t1, 'stream-1-chunks-2');
});

test('offline GigaAM v4 mode buffers audio and supports back-to-back takes', async () => {
  const { bridge, offlineConfig, createdStreams, freedStreams } =
    createHarness();

  const s1 = await bridge.prepare(offlineConfig);
  bridge.begin(s1);
  bridge.feed(s1, new Float32Array(1600));
  bridge.feed(s1, new Float32Array(800));
  const t1 = await bridge.finalize(s1);
  bridge.dispose(s1);

  const s2 = await bridge.prepare(offlineConfig);
  bridge.begin(s2);
  bridge.dispose(s1); // stale dispose must not clear take 2's buffer
  bridge.feed(s2, new Float32Array(3200));
  const t2 = await bridge.finalize(s2);
  bridge.dispose(s2);

  assert.equal(t1, 'offline-1-dim64-samples-2400');
  assert.equal(t2, 'offline-2-dim64-samples-3200');
  assert.equal(createdStreams.length, 2);
  assert.deepEqual(freedStreams, [1, 2]);
});
