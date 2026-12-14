// Dedicated Web Worker running sherpa-onnx WebAssembly streaming ASR.
// Downloads and caches language-specific ONNX models from Cloudflare R2 in
// Cache Storage, mounts them into Emscripten's virtual FS, and decodes 16 kHz
// mono float32 PCM chunks off the main thread.
'use strict';

var MODEL_CACHE = 'mneme-sherpa-models-v1';
var wasmModule = null;
var wasmLoadedFrom = null;
var recognizer = null;
var loadedModelId = null;
var stream = null;
var lastText = '';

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

async function prepareRecognizer(config) {
  var Module = await ensureWasmLoaded(config.wasmBaseUrl);
  if (recognizer && loadedModelId === config.modelId) {
    return;
  }

  if (stream) {
    stream.free();
    stream = null;
  }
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

  var recognizerConfig = {
    featConfig: {
      sampleRate: 16000,
      featureDim: 80,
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
      modelType: '',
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

  recognizer = createOnlineRecognizer(Module, recognizerConfig);
  loadedModelId = config.modelId;
}

function beginStream() {
  if (!recognizer) {
    throw new Error('Recognizer not prepared');
  }
  if (stream) {
    stream.free();
    stream = null;
  }
  stream = recognizer.createStream();
  lastText = '';
}

function feedSamples(samples) {
  if (!recognizer || !stream || !samples || samples.length === 0) return;
  stream.acceptWaveform(16000, samples);
  while (recognizer.isReady(stream)) {
    recognizer.decode(stream);
  }
  var result = recognizer.getResult(stream);
  var text = (result && result.text ? String(result.text) : '').trim();
  if (text !== lastText) {
    lastText = text;
    self.postMessage({ type: 'transcript', text: text });
  }
}

function finalizeStream() {
  if (!recognizer || !stream) return lastText;
  // Append 0.6s of trailing silence so the streaming Zipformer flushes the
  // final words cleanly.
  stream.acceptWaveform(16000, new Float32Array(9600));
  stream.inputFinished();
  while (recognizer.isReady(stream)) {
    recognizer.decode(stream);
  }
  var result = recognizer.getResult(stream);
  var text = (result && result.text ? String(result.text) : '').trim();
  stream.free();
  stream = null;
  lastText = text;
  return text;
}

self.onmessage = async function (event) {
  var msg = event.data || {};
  var id = msg.id;
  try {
    switch (msg.type) {
      case 'prepare':
        await prepareRecognizer(msg.config);
        self.postMessage({ id: id, ok: true });
        break;
      case 'begin':
        beginStream();
        self.postMessage({ id: id, ok: true });
        break;
      case 'feed':
        feedSamples(msg.samples);
        break;
      case 'finalize':
        var finalText = finalizeStream();
        self.postMessage({ id: id, ok: true, text: finalText });
        break;
      case 'dispose':
        if (stream) {
          stream.free();
          stream = null;
        }
        lastText = '';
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
};
