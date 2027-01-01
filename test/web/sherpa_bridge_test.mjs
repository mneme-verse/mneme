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
function createHarness({
  prepareDelayMs = 0,
  fetchDelayMs = 0,
  withVad = false,
  withHotwords = false,
  tokensText = '',
  throwOnFeed = false,
  throwOnDecode = false,
  fetchOverride = null,
} = {}) {
  const createdStreams = [];
  const freedStreams = [];
  const vadStats = { resets: 0, flushes: 0, freed: 0, configs: [] };
  const recognizerConfigs = [];
  const hotwordCalls = [];
  let streamSeq = 0;

  // Mock CircularBuffer matching sherpa-onnx-vad.js API
  class MockCircularBuffer {
    constructor() {
      this.data = [];
    }
    push(samples) {
      for (let i = 0; i < samples.length; i++) {
        this.data.push(samples[i]);
      }
    }
    size() {
      return this.data.length;
    }
    head() {
      return 0;
    }
    get(startIndex, n) {
      return Float32Array.from(this.data.slice(startIndex, startIndex + n));
    }
    pop(n) {
      this.data.splice(0, n);
    }
    reset() {
      this.data = [];
    }
    free() {
      this.data = [];
    }
  }

  // Mock Silero VAD: treats any window with max(|s|) >= 0.5 as speech and
  // quieter windows as silence; emits a segment when speech is followed by a
  // silence window or on flush().
  function mockCreateVad(_module, cfg) {
    vadStats.configs.push(cfg);
    let activeSpeech = [];
    let activeStart = 0;
    let totalSamples = 0;
    const segments = [];
    return {
      acceptWaveform(samples) {
        let peak = 0;
        for (let i = 0; i < samples.length; i++) {
          const v = Math.abs(samples[i]);
          if (v > peak) peak = v;
        }
        if (peak >= 0.5) {
          if (activeSpeech.length === 0) activeStart = totalSamples;
          activeSpeech.push(Float32Array.from(samples));
        } else if (activeSpeech.length > 0) {
          const total = activeSpeech.reduce((acc, c) => acc + c.length, 0);
          const merged = new Float32Array(total);
          let off = 0;
          for (const c of activeSpeech) {
            merged.set(c, off);
            off += c.length;
          }
          segments.push({ start: activeStart, samples: merged });
          activeSpeech = [];
        }
        totalSamples += samples.length;
      },
      isEmpty() {
        return segments.length === 0;
      },
      front() {
        return segments[0];
      },
      pop() {
        segments.shift();
      },
      flush() {
        vadStats.flushes++;
        if (activeSpeech.length > 0) {
          const total = activeSpeech.reduce((acc, c) => acc + c.length, 0);
          const merged = new Float32Array(total);
          let off = 0;
          for (const c of activeSpeech) {
            merged.set(c, off);
            off += c.length;
          }
          segments.push({ start: activeStart, samples: merged });
          activeSpeech = [];
        }
      },
      reset() {
        vadStats.resets++;
        activeSpeech = [];
        activeStart = 0;
        totalSamples = 0;
        segments.length = 0;
      },
      free() {
        vadStats.freed++;
        activeSpeech = [];
        segments.length = 0;
      },
    };
  }

  function makeMockModule() {
    const encoder = new TextEncoder();
    const decoder = new TextDecoder();
    const heap = new Uint8Array(64 * 1024);
    let heapPtr = 64;
    const mod = {
      FS: {
        mkdir: () => {},
        writeFile: () => {},
      },
      lengthBytesUTF8(str) {
        return encoder.encode(str).length;
      },
      stringToUTF8(str, ptr, maxBytes) {
        const bytes = encoder.encode(str + '\0');
        heap.set(bytes.subarray(0, maxBytes), ptr);
      },
      _malloc(size) {
        const ptr = heapPtr;
        heapPtr += Math.max(8, (size + 7) & ~7);
        return ptr;
      },
      _free() {},
    };
    function readStr(ptr) {
      let end = ptr;
      while (heap[end]) end++;
      return decoder.decode(heap.subarray(ptr, end));
    }
    if (withHotwords) {
      mod._SherpaOnnxCreateOfflineStreamWithHotwords = (_handle, hwPtr) => {
        const hw = readStr(hwPtr);
        const s = makeOfflineStream(hw);
        hotwordCalls.push({ mode: 'offline', hotwords: hw, id: s.id });
        return s.handle;
      };
      mod._SherpaOnnxCreateOnlineStreamWithHotwords = (_handle, hwPtr) => {
        const hw = readStr(hwPtr);
        const s = makeOnlineStream(hw);
        hotwordCalls.push({ mode: 'online', hotwords: hw, id: s.id });
        return s.handle;
      };
    }
    return mod;
  }

  const streamByHandle = new Map();

  function makeOnlineStream(hotwords = '') {
    const id = ++streamSeq;
    const s = {
      id,
      handle: id,
      hotwords,
      chunks: [],
      freed: false,
      finished: false,
      acceptWaveform(_sr, samples) {
        if (throwOnFeed) throw new Error('feed failed');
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
    streamByHandle.set(id, s);
    return s;
  }

  function makeOfflineStream(hotwords = '') {
    const id = ++streamSeq;
    const s = {
      id,
      handle: id,
      hotwords,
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
    streamByHandle.set(id, s);
    return s;
  }

  class MockOfflineStream {
    constructor(handle) {
      return streamByHandle.get(handle);
    }
  }

  class MockOnlineStream {
    constructor(handle) {
      return streamByHandle.get(handle);
    }
  }

  // Worker sandbox
  let inFlightFetches = 0;
  let maxInFlightFetches = 0;
  const fetchedUrls = [];
  const workerGlobal = {
    console,
    Promise,
    Set,
    Uint8Array,
    Float32Array,
    TextDecoder,
    URL,
    setTimeout,
    clearTimeout,
    OfflineStream: MockOfflineStream,
    OnlineStream: MockOnlineStream,
    importScripts: () => {},
    fetch: async (url) => {
      inFlightFetches++;
      maxInFlightFetches = Math.max(maxInFlightFetches, inFlightFetches);
      fetchedUrls.push(url);
      try {
        if (fetchDelayMs > 0) {
          await new Promise((r) => setTimeout(r, fetchDelayMs));
        }
        if (fetchOverride) {
          const override = await fetchOverride(url);
          if (override !== undefined) return override;
        }
        return {
          ok: true,
          clone() {
            return this;
          },
          arrayBuffer: async () =>
            url.endsWith('tokens.txt') && tokensText
              ? new TextEncoder().encode(tokensText).buffer
              : new ArrayBuffer(8),
        };
      } finally {
        inFlightFetches--;
      }
    },
    createSherpaOnnxAsrModule: async () => {
      if (prepareDelayMs > 0) {
        await new Promise((r) => setTimeout(r, prepareDelayMs));
      }
      return makeMockModule();
    },
    createOnlineRecognizer: (_module, cfg) => {
      recognizerConfigs.push({ mode: 'online', cfg });
      return {
        handle: 1,
        createStream() {
          return makeOnlineStream('');
        },
        isReady: () => false,
        decode: () => {},
        getResult(s) {
          return {
            text: `stream-${s.id}-chunks-${s.chunks.length}`,
            tokens: ['stream', `-${s.id}`],
            timestamps: [0.08, 0.24],
          };
        },
        free: () => {},
      };
    },
    OfflineRecognizer: class MockOfflineRecognizer {
      constructor(cfg) {
        this.cfg = cfg;
        this.handle = 2;
        recognizerConfigs.push({ mode: 'offline', cfg });
      }
      createStream() {
        return makeOfflineStream('');
      }
      decode() {
        if (throwOnDecode) {
          throw new Error('decode boom');
        }
      }
      getResult(s) {
        const hwTag = s.hotwords ? `-hw` : '';
        return {
          text: `offline-${s.id}-dim${this.cfg.featConfig.featureDim}-samples-${s.totalSamples}${hwTag}`,
          tokens: ['off', 'line'],
          timestamps: [0.1, 0.3],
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
  if (withVad) {
    workerGlobal.CircularBuffer = MockCircularBuffer;
    workerGlobal.createVad = mockCreateVad;
  }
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
    vadModelUrl: 'https://r2.test/silero_vad.onnx',
  });

  return {
    bridge: mainGlobal.MnemeSherpaAsr,
    config,
    offlineConfig,
    createdStreams,
    freedStreams,
    vadStats,
    recognizerConfigs,
    hotwordCalls,
    fetchStats: () => ({ maxInFlightFetches, fetchedUrls }),
    triggerWorkerError(message) {
      if (workerInstance && workerInstance.onerror) {
        workerInstance.onerror({ message });
      }
    },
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

test('offline GigaAM v4 falls back to adaptive energy VAD without Silero VAD', async () => {
  const { bridge, offlineConfig, createdStreams, freedStreams } =
    createHarness({ withVad: false });
  const energyCfg = JSON.stringify({
    ...JSON.parse(offlineConfig),
    vad: {
      sampleRate: 16000,
      frameSize: 512,
      minSpeechFrames: 2,
      minSilenceFrames: 2,
      preRollFrames: 1,
      maxSpeechFrames: 100,
    },
  });
  const speech = (n) => new Float32Array(n).fill(0.25);
  const silence = (n) => new Float32Array(n).fill(0.0);

  const s1 = await bridge.prepare(energyCfg);
  bridge.begin(s1);
  // Leading silence must be skipped.
  bridge.feed(s1, silence(1024));
  await new Promise((r) => setTimeout(r, 10));
  assert.equal(createdStreams.length, 0);

  // Speech + pause streams segment live (1 pre-roll + 2 voiced + 2 silence = 5 frames = 2560 samples).
  bridge.feed(s1, speech(1024));
  bridge.feed(s1, silence(1024));
  await new Promise((r) => setTimeout(r, 10));
  assert.equal(createdStreams.length, 1);
  assert.equal(bridge.getText(s1), 'offline-1-dim64-samples-2560');

  // Tail speech flushed on finalize.
  bridge.feed(s1, speech(1024));
  const t1 = await bridge.finalize(s1);
  bridge.dispose(s1);

  assert.equal(
    t1,
    'offline-1-dim64-samples-2560 offline-2-dim64-samples-1024',
  );

  // Take 2 resets energy VAD cleanly and ignores stale dispose.
  const s2 = await bridge.prepare(energyCfg);
  bridge.begin(s2);
  bridge.dispose(s1);
  bridge.feed(s2, speech(1536));
  const t2 = await bridge.finalize(s2);
  bridge.dispose(s2);

  assert.equal(t2, 'offline-3-dim64-samples-1536');
  assert.equal(createdStreams.length, 3);
  assert.deepEqual(freedStreams, [1, 2, 3]);
});

test('offline GigaAM v4 with Silero VAD uses Android-aligned defaults and custom overrides', async () => {
  const { bridge, offlineConfig, createdStreams, freedStreams, vadStats } =
    createHarness({ withVad: true });

  const speech = (n) => new Float32Array(n).fill(0.8);
  const silence = (n) => new Float32Array(n).fill(0.0);

  const s1 = await bridge.prepare(offlineConfig);
  assert.equal(vadStats.configs.length, 1);
  assert.equal(vadStats.configs[0].sileroVad.minSilenceDuration, 0.768);
  assert.equal(vadStats.configs[0].sileroVad.minSpeechDuration, 0.256);
  assert.equal(vadStats.configs[0].sileroVad.windowSize, 512);
  assert.equal(vadStats.configs[0].sileroVad.threshold, 0.5);

  bridge.begin(s1);

  // Leading silence should produce no decode streams.
  bridge.feed(s1, silence(1024));
  await new Promise((r) => setTimeout(r, 10));
  assert.equal(createdStreams.length, 0);
  assert.equal(bridge.getText(s1), '');

  // Speech segment 1 (1024 samples) followed by silence triggers live decode.
  bridge.feed(s1, speech(1024));
  bridge.feed(s1, silence(512));
  await new Promise((r) => setTimeout(r, 10));
  assert.equal(createdStreams.length, 1);
  assert.equal(bridge.getText(s1), 'offline-1-dim64-samples-1024');

  // Speech segment 2 (700 samples, including <512 tail) flushed on finalize.
  bridge.feed(s1, speech(700));
  const t1 = await bridge.finalize(s1);
  bridge.dispose(s1);

  assert.equal(
    t1,
    'offline-1-dim64-samples-1024 offline-2-dim64-samples-700',
  );
  assert.equal(vadStats.flushes, 1);

  // Take 2 with custom VAD overrides re-initializes Silero VAD and resets cleanly.
  const customVadConfig = JSON.stringify({
    ...JSON.parse(offlineConfig),
    vad: { minSilenceDuration: 0.4, minSpeechDuration: 0.2, frameSize: 512 },
  });
  const s2 = await bridge.prepare(customVadConfig);
  assert.equal(vadStats.configs.length, 2);
  assert.equal(vadStats.configs[1].sileroVad.minSilenceDuration, 0.4);
  assert.equal(vadStats.configs[1].sileroVad.minSpeechDuration, 0.2);

  bridge.begin(s2);
  bridge.feed(s2, speech(512));
  const t2 = await bridge.finalize(s2);
  bridge.dispose(s2);

  assert.equal(t2, 'offline-3-dim64-samples-512');
  assert.equal(createdStreams.length, 3);
  assert.deepEqual(freedStreams, [1, 2, 3]);
  assert.ok(vadStats.resets >= 2);
});

test('SentencePiece hotwords pre-tokenize cleanly and fall back to greedy_search without C API', async () => {
  const mixedTokens = [
    '<unk> 0',
    '▁вер 1',
    '▁Вер 2',
    'ую 3',
    '▁у 4',
    '▁У 5',
    '▁одно 6',
    '<blk> 7',
  ].join('\n');

  // Without C API hotwords exports -> greedy_search.
  const noHw = createHarness({ withHotwords: false, tokensText: mixedTokens });
  const sNoHw = await noHw.bridge.prepare(noHw.offlineConfig);
  assert.equal(noHw.recognizerConfigs[0].cfg.decodingMethod, 'greedy_search');
  noHw.bridge.dispose(sNoHw);

  // With C API hotwords exports -> modified_beam_search + validated hotword lines.
  const hw = createHarness({
    withVad: true,
    withHotwords: true,
    tokensText: mixedTokens,
  });
  const cfgWithVocab = JSON.stringify({
    ...JSON.parse(hw.offlineConfig),
    vocabulary: ['верую', 'одно', 'bad/slash', 'bad:colon', 'unknownword'],
  });
  const sHw = await hw.bridge.prepare(cfgWithVocab);
  assert.equal(hw.recognizerConfigs[0].cfg.decodingMethod, 'modified_beam_search');
  assert.equal(hw.recognizerConfigs[0].cfg.maxActivePaths, 4);
  assert.equal(hw.recognizerConfigs[0].cfg.hotwordsScore, 0.8);

  hw.bridge.begin(sHw);
  hw.bridge.feed(sHw, new Float32Array(512).fill(0.8));
  hw.bridge.feed(sHw, new Float32Array(512).fill(0.0));
  await new Promise((r) => setTimeout(r, 10));
  assert.equal(hw.hotwordCalls.length, 1);
  assert.equal(hw.hotwordCalls[0].mode, 'offline');
  // 'верую' emits both original and flipped case; 1-piece 'одно', '/', ':',
  // and unknown words are strictly skipped.
  assert.equal(hw.hotwordCalls[0].hotwords, '▁вер ую\n▁Вер ую');
  await hw.bridge.finalize(sHw);
  hw.bridge.dispose(sHw);

  // Uppercase-only token table uppercases vocabulary terms.
  const upperTokens = ['<unk> 0', '▁MO 1', 'ON 2', '<blk> 3'].join('\n');
  const upperHw = createHarness({ withHotwords: true, tokensText: upperTokens });
  const onlineCfg = JSON.stringify({
    ...JSON.parse(upperHw.config),
    vocabulary: ['moon'],
  });
  const sUpper = await upperHw.bridge.prepare(onlineCfg);
  assert.equal(
    upperHw.recognizerConfigs[0].cfg.decodingMethod,
    'modified_beam_search',
  );
  upperHw.bridge.begin(sUpper);
  await new Promise((r) => setTimeout(r, 10));
  assert.equal(upperHw.hotwordCalls.length, 1);
  assert.equal(upperHw.hotwordCalls[0].mode, 'online');
  assert.equal(upperHw.hotwordCalls[0].hotwords, '▁MO ON');
  await upperHw.bridge.finalize(sUpper);
  upperHw.bridge.dispose(sUpper);
});

test('offline mode retains up to 3 unboosted segments, re-decodes once on setVocabulary, and refreshes cache on take 2', async () => {
  const tokens = ['<unk> 0', '▁вер 1', 'ую 2', '<blk> 3'].join('\n');
  const { bridge, offlineConfig, hotwordCalls, createdStreams } = createHarness(
    { withVad: true, withHotwords: true, tokensText: tokens },
  );
  const speech = () => new Float32Array(512).fill(0.8);
  const silence = () => new Float32Array(512).fill(0.0);

  const s1 = await bridge.prepare(offlineConfig);
  const pushed = [];
  bridge.setCallbacks(s1, (text) => pushed.push(text), () => {});
  bridge.begin(s1);

  // Emit 4 unboosted segments; only the first 3 are retained for re-decode.
  for (let i = 0; i < 4; i++) {
    bridge.feed(s1, speech());
    bridge.feed(s1, silence());
  }
  await new Promise((r) => setTimeout(r, 15));
  assert.equal(createdStreams.length, 4);
  assert.equal(hotwordCalls.length, 0);

  // First non-empty vocabulary triggers one-shot re-decode of slots 0..2.
  bridge.setVocabulary(s1, JSON.stringify(['верую']));
  await new Promise((r) => setTimeout(r, 15));
  assert.equal(hotwordCalls.length, 3);
  assert.equal(createdStreams.length, 7);
  assert.ok(pushed.at(-1).includes('-hw'));

  // Second setVocabulary does NOT re-decode again.
  bridge.setVocabulary(s1, JSON.stringify(['верую', 'еще']));
  await new Promise((r) => setTimeout(r, 10));
  assert.equal(hotwordCalls.length, 3);
  await bridge.finalize(s1);
  bridge.dispose(s1);

  // Take 2 on the SAME cached recognizer with empty vocabulary MUST NOT reuse
  // stale hotwords from Take 1.
  const s2 = await bridge.prepare(
    JSON.stringify({ ...JSON.parse(offlineConfig), vocabulary: [] }),
  );
  bridge.begin(s2);
  bridge.feed(s2, speech());
  bridge.feed(s2, silence());
  await new Promise((r) => setTimeout(r, 10));
  assert.equal(hotwordCalls.length, 3);
  await bridge.finalize(s2);
  bridge.dispose(s2);
});

test('setCallbacks pushes transcripts and async feed/worker errors', async () => {
  const errFeed = createHarness({ throwOnFeed: true });
  const feedErrors = [];
  const s1 = await errFeed.bridge.prepare(errFeed.config);
  errFeed.bridge.setCallbacks(s1, () => {}, (e) => feedErrors.push(e));
  errFeed.bridge.begin(s1);
  errFeed.bridge.feed(s1, new Float32Array(1600));
  await new Promise((r) => setTimeout(r, 10));
  assert.deepEqual(feedErrors, ['feed failed']);
  assert.throws(() => errFeed.bridge.feed(s1, new Float32Array(16)), /feed failed/);

  const crashHarness = createHarness();
  const crashErrors = [];
  const s2 = await crashHarness.bridge.prepare(crashHarness.config);
  crashHarness.bridge.setCallbacks(s2, () => {}, (e) => crashErrors.push(e));
  crashHarness.triggerWorkerError('sherpa crashed');
  assert.deepEqual(crashErrors, ['sherpa crashed']);
  assert.throws(
    () => crashHarness.bridge.feed(s2, new Float32Array(16)),
    /sherpa crashed/,
  );
});

test('prepare reports downloading and loading progress events', async () => {
  const { bridge, config } = createHarness();
  const events = [];
  await bridge.prepare(config, (raw) => {
    events.push(JSON.parse(raw));
  });
  assert.ok(events.some((e) => e.stage === 'downloading' && e.totalBytes > 0));
  assert.ok(events.some((e) => e.stage === 'loading'));
});

test('prepare fetches model files sequentially to limit peak RAM', async () => {
  const { bridge, config, fetchStats } = createHarness({ fetchDelayMs: 5 });
  await bridge.prepare(config);
  const { maxInFlightFetches, fetchedUrls } = fetchStats();
  assert.equal(maxInFlightFetches, 1);
  assert.deepEqual(fetchedUrls, [
    'https://r2.test/encoder.onnx',
    'https://r2.test/decoder.onnx',
    'https://r2.test/joiner.onnx',
    'https://r2.test/tokens.txt',
  ]);
});

test('per-phrase :score overrides apply by term type and honor hotwordsScore=0', async () => {
  const tokens = [
    '<unk> 0',
    '▁вер 1',
    'ую 2',
    '▁у 3',
    '▁мой 4',
    '▁дя 5',
    'дя 6',
    '<blk> 7',
  ].join('\n');

  const hw = createHarness({
    withVad: true,
    withHotwords: true,
    tokensText: tokens,
  });
  const cfg = JSON.stringify({
    ...JSON.parse(hw.offlineConfig),
    offline: {
      hotwordsScore: 1.5,
      hotwordsWordScore: 1.5,
      hotwordsPrepScore: 0.4,
      hotwordsPhraseScore: 1.2,
    },
    vocabulary: ['верую', 'у верую', 'мой дядя'],
  });
  const s1 = await hw.bridge.prepare(cfg);
  hw.bridge.begin(s1);
  hw.bridge.feed(s1, new Float32Array(512).fill(0.8));
  hw.bridge.feed(s1, new Float32Array(512).fill(0.0));
  await new Promise((r) => setTimeout(r, 10));
  assert.equal(hw.hotwordCalls.length, 1);
  assert.equal(
    hw.hotwordCalls[0].hotwords,
    '▁вер ую\n▁у ▁вер ую :0.40\n▁мой ▁дя дя :1.20',
  );
  await hw.bridge.finalize(s1);
  hw.bridge.dispose(s1);

  // prepScore <= 0 omits 1-char preposition phrases completely (never emits :0.00).
  const cfgSkipPrep = JSON.stringify({
    ...JSON.parse(hw.offlineConfig),
    offline: {
      hotwordsScore: 1.5,
      hotwordsWordScore: 1.0,
      hotwordsPrepScore: 0.0,
      hotwordsPhraseScore: 1.5,
    },
    vocabulary: ['верую', 'у верую', 'мой дядя'],
  });
  const s2 = await hw.bridge.prepare(cfgSkipPrep);
  hw.bridge.begin(s2);
  hw.bridge.feed(s2, new Float32Array(512).fill(0.8));
  hw.bridge.feed(s2, new Float32Array(512).fill(0.0));
  await new Promise((r) => setTimeout(r, 10));
  assert.equal(hw.hotwordCalls.length, 2);
  assert.equal(hw.hotwordCalls[1].hotwords, '▁вер ую :1.00\n▁мой ▁дя дя');
  await hw.bridge.finalize(s2);
  hw.bridge.dispose(s2);

  // hotwordsScore <= 0 disables hotwords entirely (matching sherpa-onnx v2.0.4).
  const cfgZero = JSON.stringify({
    ...JSON.parse(hw.offlineConfig),
    offline: {
      hotwordsScore: 0.0,
      hotwordsWordScore: 1.5,
      hotwordsPrepScore: 1.5,
      hotwordsPhraseScore: 1.5,
    },
    vocabulary: ['верую', 'у верую', 'мой дядя'],
  });
  const s3 = await hw.bridge.prepare(cfgZero);
  hw.bridge.begin(s3);
  hw.bridge.feed(s3, new Float32Array(512).fill(0.8));
  hw.bridge.feed(s3, new Float32Array(512).fill(0.0));
  await new Promise((r) => setTimeout(r, 10));
  assert.equal(hw.hotwordCalls.length, 2);
  await hw.bridge.finalize(s3);
  hw.bridge.dispose(s3);
});

test('setVocabulary for a prepared session is retained until begin() while another session is active', async () => {
  const tokens = ['<unk> 0', '▁вер 1', 'ую 2', '<blk> 3'].join('\n');
  const hw = createHarness({
    withVad: true,
    withHotwords: true,
    tokensText: tokens,
  });
  const cfg = JSON.stringify({
    ...JSON.parse(hw.offlineConfig),
    offline: {
      hotwordsScore: 1.5,
      hotwordsWordScore: 1.5,
      hotwordsPrepScore: 0.4,
      hotwordsPhraseScore: 1.2,
    },
  });
  const s1 = await hw.bridge.prepare(cfg);
  hw.bridge.begin(s1);
  const s2 = await hw.bridge.prepare(cfg);
  // Push vocabulary for s2 while s1 is still the active session in the worker.
  hw.bridge.setVocabulary(s2, JSON.stringify(['верую']));
  await new Promise((r) => setTimeout(r, 10));

  await hw.bridge.finalize(s1);
  hw.bridge.dispose(s1);

  hw.bridge.begin(s2);
  hw.bridge.feed(s2, new Float32Array(512).fill(0.8));
  hw.bridge.feed(s2, new Float32Array(512).fill(0.0));
  await new Promise((r) => setTimeout(r, 10));
  assert.ok(hw.hotwordCalls.length >= 1);
  assert.match(hw.hotwordCalls[hw.hotwordCalls.length - 1].hotwords, /▁вер ую/);
  await hw.bridge.finalize(s2);
  hw.bridge.dispose(s2);
});

test('concurrent prepare calls keep progress listeners active until both finish', async () => {
  const h = createHarness({ prepareDelayMs: 25 });
  const eventsA = [];
  const eventsB = [];
  await Promise.all([
    h.bridge.prepare(h.config, (raw) => eventsA.push(JSON.parse(raw))),
    h.bridge.prepare(h.config, (raw) => eventsB.push(JSON.parse(raw))),
  ]);
  assert.ok(eventsA.some((e) => e.stage === 'loading'));
  assert.ok(eventsB.some((e) => e.stage === 'loading'));
});

test('prepare retries Silero VAD download after a transient fetch failure', async () => {
  let vadAttempts = 0;
  const h = createHarness({
    withVad: true,
    fetchOverride: async (url) => {
      if (url.endsWith('silero_vad.onnx')) {
        vadAttempts++;
        if (vadAttempts === 1) {
          return { ok: false, status: 404 };
        }
      }
      return undefined;
    },
  });
  const s1 = await h.bridge.prepare(h.offlineConfig);
  assert.equal(vadAttempts, 1);
  assert.equal(h.vadStats.configs.length, 0);
  h.bridge.dispose(s1);

  const s2 = await h.bridge.prepare(h.offlineConfig);
  assert.equal(vadAttempts, 2);
  assert.equal(h.vadStats.configs.length, 1);
  h.bridge.dispose(s2);
});

test('fetchCachedBytes does not amplify non-retryable HTTP errors into 16 requests', async () => {
  let encoderAttempts = 0;
  const h = createHarness({
    fetchOverride: async (url) => {
      if (url.endsWith('encoder.onnx')) {
        encoderAttempts++;
        return { ok: false, status: 404 };
      }
      return undefined;
    },
  });
  await assert.rejects(() => h.bridge.prepare(h.config), /HTTP 404/);
  assert.equal(encoderAttempts, 1);
});

test('getTokensJson exposes timestamps for online and offline live+finalize and clears on begin', async () => {
  // Online streaming mode.
  const online = createHarness();
  const s1 = await online.bridge.prepare(online.config);
  assert.equal(online.bridge.getTokensJson(s1), '[]');
  online.bridge.begin(s1);
  online.bridge.feed(s1, new Float32Array(1600));
  await new Promise((r) => setTimeout(r, 10));
  const onlineLive = JSON.parse(online.bridge.getTokensJson(s1));
  assert.equal(onlineLive.length, 2);
  assert.equal(onlineLive[0].t0, 80);
  assert.equal(onlineLive[0].t1, 240);
  assert.equal(onlineLive[0].t, 'stream');
  assert.equal(onlineLive[1].t, '-1');

  await online.bridge.finalize(s1);
  const onlineFinal = JSON.parse(online.bridge.getTokensJson(s1));
  assert.equal(onlineFinal.length, 2);
  assert.equal(onlineFinal[0].t, 'stream');

  // begin() on a new session starts with cleared tokens.
  const s2 = await online.bridge.prepare(online.config);
  online.bridge.begin(s2);
  assert.equal(online.bridge.getTokensJson(s2), '[]');
  online.bridge.dispose(s1);
  online.bridge.dispose(s2);

  // Offline VAD mode with multiple segments accumulates frame offsets.
  const offline = createHarness({ withVad: true });
  const s3 = await offline.bridge.prepare(offline.offlineConfig);
  const speech = () => new Float32Array(8192).fill(0.8);
  const silence = () => new Float32Array(512).fill(0.0);
  offline.bridge.begin(s3);
  offline.bridge.feed(s3, speech());
  offline.bridge.feed(s3, silence());
  await new Promise((r) => setTimeout(r, 15));
  const seg1Tokens = JSON.parse(offline.bridge.getTokensJson(s3));
  assert.equal(seg1Tokens.length, 2);
  assert.equal(seg1Tokens[0].t, 'off');
  assert.equal(seg1Tokens[0].t0, 100);
  assert.equal(seg1Tokens[0].t1, 300);

  offline.bridge.feed(s3, speech());
  await offline.bridge.finalize(s3);
  const allTokens = JSON.parse(offline.bridge.getTokensJson(s3));
  assert.equal(allTokens.length, 5);
  assert.equal(allTokens[2].t, ' ');
  assert.equal(allTokens[2].t0, seg1Tokens[1].t1);
  assert.ok(allTokens[3].t0 >= seg1Tokens[1].t1);
  assert.equal(allTokens[3].t, 'off');
  offline.bridge.dispose(s3);
});



