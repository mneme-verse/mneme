// Dedicated Web Worker running sherpa-onnx WebAssembly ASR (both online
// streaming transducers and offline NeMo transducers such as GigaAM v4).
// Downloads and caches language-specific ONNX models from Cloudflare R2 in
// Cache Storage, mounts them into Emscripten's virtual FS, and decodes 16 kHz
// mono float32 PCM chunks off the main thread.
//
// All incoming messages are strictly serialized through `messageQueue` and
// tagged with `sessionId` so a delayed `dispose` from a finished take can
// never free a newer take's stream.
'use strict';

var MODEL_CACHE = 'mneme-sherpa-models-v1';
var wasmModule = null;
var wasmLoadedFrom = null;
var recognizer = null;
var loadedModelId = null;
var loadedMode = 'online';
var stream = null;
var offlineChunks = [];
var offlineSampleCount = 0;
var activeSessionId = null;
var lastText = '';
var messageQueue = Promise.resolve();

async function fetchCachedBytes(url) {
  if ('caches' in self) {
    var cache = await caches.open(MODEL_CACHE);
    var cached = await cache.match(url);
    if (cached) {
      return new Uint8Array(await cached.arrayBuffer());
    }
    var response = await fetch(url, { mode: 'cors' });
    if (!response.ok) {
      throw new Error('Failed to fetch ' + url + ' (HTTP ' + response.status + ')');
    }
    var copy = response.clone();
    var bytes = new Uint8Array(await response.arrayBuffer());
    try {
      await cache.put(url, copy);
    } catch (_) {
      // Continue even if Cache Storage quota is full.
    }
    return bytes;
  }
  var fallback = await fetch(url, { mode: 'cors' });
  if (!fallback.ok) {
    throw new Error('Failed to fetch ' + url + ' (HTTP ' + fallback.status + ')');
  }
  return new Uint8Array(await fallback.arrayBuffer());
}

function ensureDir(FS, path) {
  var parts = path.split('/').filter(Boolean);
  var current = '';
  for (var i = 0; i < parts.length; i++) {
    current += '/' + parts[i];
    try {
      FS.mkdir(current);
    } catch (_) {
      // Directory already exists.
    }
  }
}

async function ensureWasmLoaded(wasmBaseUrl) {
  if (wasmModule && wasmLoadedFrom === wasmBaseUrl) {
    return wasmModule;
  }
  var base = wasmBaseUrl.endsWith('/') ? wasmBaseUrl : wasmBaseUrl + '/';
  try {
    importScripts(base + 'sherpa-onnx-online-stream.js');
  } catch (_) {
    // sherpa-onnx v2.0.4 defines OnlineStream inside sherpa-onnx-asr.js.
  }
  importScripts(
    base + 'sherpa-onnx-asr.js',
    base + 'sherpa-onnx-wasm-main-asr.js'
  );
  if (typeof self.createSherpaOnnxAsrModule !== 'function') {
    throw new Error(
      'sherpa-onnx WASM runtime missing (expected createSherpaOnnxAsrModule in ' +
        base +
        'sherpa-onnx-wasm-main-asr.js)'
    );
  }
  wasmModule = await self.createSherpaOnnxAsrModule({
    locateFile: function (path) {
      return base + path;
    },
  });
  wasmLoadedFrom = wasmBaseUrl;
  return wasmModule;
}

function clearActiveStream() {
  if (stream) {
    stream.free();
    stream = null;
  }
  offlineChunks = [];
  offlineSampleCount = 0;
  activeSessionId = null;
}

async function prepareRecognizer(config) {
  var Module = await ensureWasmLoaded(config.wasmBaseUrl);
  var mode = config.mode === 'offline' ? 'offline' : 'online';
  if (recognizer && loadedModelId === config.modelId && loadedMode === mode) {
    return;
  }

  clearActiveStream();
  if (recognizer) {
    recognizer.free();
    recognizer = null;
    loadedModelId = null;
  }

  var modelDir = '/models/' + config.modelId;
  ensureDir(Module.FS, modelDir);

  var files = [
    ['encoder.onnx', config.encoderUrl],
    ['decoder.onnx', config.decoderUrl],
    ['joiner.onnx', config.joinerUrl],
    ['tokens.txt', config.tokensUrl],
  ];

  var downloaded = await Promise.all(
    files.map(function (entry) {
      return fetchCachedBytes(entry[1]).then(function (bytes) {
        return [entry[0], bytes];
      });
    })
  );

  for (var i = 0; i < downloaded.length; i++) {
    var fileName = downloaded[i][0];
    var fileBytes = downloaded[i][1];
    Module.FS.writeFile(modelDir + '/' + fileName, fileBytes);
  }

  var featureDim = Number(config.featureDim) || 80;
  var modelType = config.modelType || '';

  if (mode === 'offline') {
    var offlineConfig = {
      featConfig: {
        sampleRate: 16000,
        featureDim: featureDim,
      },
      modelConfig: {
        transducer: {
          encoder: modelDir + '/encoder.onnx',
          decoder: modelDir + '/decoder.onnx',
          joiner: modelDir + '/joiner.onnx',
        },
        tokens: modelDir + '/tokens.txt',
        numThreads: 1,
        provider: 'cpu',
        debug: 0,
        modelType: modelType,
      },
      decodingMethod: 'greedy_search',
      maxActivePaths: 4,
    };
    recognizer = new OfflineRecognizer(offlineConfig, Module);
  } else {
    var onlineConfig = {
      featConfig: {
        sampleRate: 16000,
        featureDim: featureDim,
      },
      modelConfig: {
        transducer: {
          encoder: modelDir + '/encoder.onnx',
          decoder: modelDir + '/decoder.onnx',
          joiner: modelDir + '/joiner.onnx',
        },
        paraformer: { encoder: '', decoder: '' },
        zipformer2Ctc: { model: '' },
        nemoCtc: { model: '' },
        toneCtc: { model: '' },
        tokens: modelDir + '/tokens.txt',
        numThreads: 1,
        provider: 'cpu',
        debug: 0,
        modelType: modelType,
        modelingUnit: '',
        bpeVocab: '',
      },
      decodingMethod: 'greedy_search',
      maxActivePaths: 4,
      enableEndpoint: 0,
      rule1MinTrailingSilence: 2.4,
      rule2MinTrailingSilence: 1.2,
      rule3MinUtteranceLength: 20,
      hotwordsFile: '',
      hotwordsScore: 1.5,
      ctcFstDecoderConfig: { graph: '', maxActive: 3000 },
      ruleFsts: '',
      ruleFars: '',
      blankPenalty: 0,
      hr: { dictDir: '', lexicon: '', ruleFsts: '' },
    };
    recognizer = createOnlineRecognizer(Module, onlineConfig);
  }

  loadedModelId = config.modelId;
  loadedMode = mode;
}

function beginStream(sessionId) {
  if (!recognizer) {
    throw new Error('Recognizer not prepared');
  }
  clearActiveStream();
  if (loadedMode === 'online') {
    stream = recognizer.createStream();
  }
  activeSessionId = sessionId || null;
  lastText = '';
}

function feedSamples(sessionId, samples) {
  if (!recognizer || !samples || samples.length === 0) return;
  if (sessionId && activeSessionId && sessionId !== activeSessionId) return;
  if (loadedMode === 'offline') {
    if (!activeSessionId) return;
    offlineChunks.push(samples);
    offlineSampleCount += samples.length;
    return;
  }
  if (!stream) return;
  stream.acceptWaveform(16000, samples);
  while (recognizer.isReady(stream)) {
    recognizer.decode(stream);
  }
  var result = recognizer.getResult(stream);
  var text = (result && result.text ? String(result.text) : '').trim();
  if (text !== lastText) {
    lastText = text;
    self.postMessage({
      type: 'transcript',
      sessionId: activeSessionId,
      text: text,
    });
  }
}

function finalizeStream(sessionId) {
  if (!recognizer) return lastText;
  if (sessionId && activeSessionId && sessionId !== activeSessionId) {
    return '';
  }

  if (loadedMode === 'offline') {
    if (!activeSessionId || offlineSampleCount === 0) {
      clearActiveStream();
      lastText = '';
      return '';
    }
    var merged = new Float32Array(offlineSampleCount);
    var offset = 0;
    for (var i = 0; i < offlineChunks.length; i++) {
      merged.set(offlineChunks[i], offset);
      offset += offlineChunks[i].length;
    }
    var offlineStream = recognizer.createStream();
    try {
      offlineStream.acceptWaveform(16000, merged);
      recognizer.decode(offlineStream);
      var offlineResult = recognizer.getResult(offlineStream);
      var offlineText = (
        offlineResult && offlineResult.text ? String(offlineResult.text) : ''
      ).trim();
      lastText = offlineText;
      return offlineText;
    } finally {
      offlineStream.free();
      clearActiveStream();
    }
  }

  if (!stream) return lastText;
  // Append 0.6s of trailing silence so the streaming Zipformer flushes the
  // final words cleanly.
  stream.acceptWaveform(16000, new Float32Array(9600));
  stream.inputFinished();
  while (recognizer.isReady(stream)) {
    recognizer.decode(stream);
  }
  var result = recognizer.getResult(stream);
  var text = (result && result.text ? String(result.text) : '').trim();
  clearActiveStream();
  lastText = text;
  return text;
}

function disposeStream(sessionId) {
  if (sessionId && activeSessionId && sessionId !== activeSessionId) {
    // Late dispose from an older take: never tear down the active session.
    return;
  }
  clearActiveStream();
  lastText = '';
}

async function handleMessage(msg) {
  var id = msg.id;
  try {
    switch (msg.type) {
      case 'prepare':
        await prepareRecognizer(msg.config);
        self.postMessage({ id: id, ok: true });
        break;
      case 'begin':
        beginStream(msg.sessionId);
        self.postMessage({ id: id, ok: true });
        break;
      case 'feed':
        feedSamples(msg.sessionId, msg.samples);
        break;
      case 'finalize':
        var finalText = finalizeStream(msg.sessionId);
        self.postMessage({ id: id, ok: true, text: finalText });
        break;
      case 'dispose':
        disposeStream(msg.sessionId);
        self.postMessage({ id: id, ok: true });
        break;
      default:
        break;
    }
  } catch (err) {
    self.postMessage({
      id: id,
      ok: false,
      error: err && err.message ? err.message : String(err),
    });
  }
}

self.onmessage = function (event) {
  var msg = event.data || {};
  messageQueue = messageQueue.then(function () {
    return handleMessage(msg);
  });
};
