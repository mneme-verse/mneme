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
var VAD_WINDOW_SIZE = 512;
var wasmModule = null;
var wasmLoadedFrom = null;
var recognizer = null;
var vad = null;
var vadBuffer = null;
var loadedModelId = null;
var loadedMode = 'online';
var loadedVadUrl = null;
var vadAttemptedUrl = null;
var stream = null;
var offlineChunks = [];
var offlineSampleCount = 0;
var vadSegmentsText = [];
var activeSessionId = null;
var lastText = '';
var messageQueue = Promise.resolve();

var MAX_FETCH_RETRIES = 3;

function isTransientHttpStatus(status) {
  return status === 408 || status === 429 || (status >= 500 && status < 600);
}

function delayMs(ms) {
  return new Promise(function (resolve) {
    setTimeout(resolve, ms);
  });
}

async function fetchResponseWithRetry(url) {
  for (var attempt = 0; ; attempt++) {
    try {
      var response = await fetch(url, { mode: 'cors' });
      if (response.ok) {
        return response;
      }
      if (!isTransientHttpStatus(response.status) || attempt >= MAX_FETCH_RETRIES) {
        throw new Error('Failed to fetch ' + url + ' (HTTP ' + response.status + ')');
      }
    } catch (err) {
      if (
        (err && err.message && err.message.indexOf('Failed to fetch ') === 0) ||
        attempt >= MAX_FETCH_RETRIES
      ) {
        throw err;
      }
    }
    await delayMs(1000 * Math.pow(2, attempt));
  }
}

function emitProgress(stage, receivedBytes, totalBytes) {
  self.postMessage({
    type: 'progress',
    stage: stage,
    receivedBytes: receivedBytes || 0,
    totalBytes: totalBytes || 0,
  });
}

function createDownloadTracker(fileCount) {
  var entries = [];
  for (var i = 0; i < fileCount; i++) {
    entries.push({ received: 0, total: 0 });
  }
  var lastEmit = 0;
  var emittedAny = false;
  return {
    update: function (index, received, total, force) {
      entries[index].received = received || 0;
      if (total > 0) entries[index].total = total;
      var now = typeof performance !== 'undefined' && performance.now
        ? performance.now()
        : Date.now();
      if (!force && emittedAny && now - lastEmit < 80) return;
      lastEmit = now;
      emittedAny = true;
      var sumReceived = 0;
      var sumTotal = 0;
      for (var j = 0; j < entries.length; j++) {
        sumReceived += entries[j].received;
        sumTotal += entries[j].total;
      }
      emitProgress('downloading', sumReceived, sumTotal);
    },
    totals: function () {
      var sumReceived = 0;
      var sumTotal = 0;
      for (var j = 0; j < entries.length; j++) {
        sumReceived += entries[j].received;
        sumTotal += entries[j].total;
      }
      return { received: sumReceived, total: sumTotal };
    },
  };
}

async function readResponseBytes(response, onProgress) {
  var contentLength =
    response.headers && typeof response.headers.get === 'function'
      ? Number(response.headers.get('content-length')) || 0
      : 0;
  if (response.body && typeof response.body.getReader === 'function') {
    var reader = response.body.getReader();
    var chunks = [];
    var received = 0;
    if (onProgress) onProgress(0, contentLength, true);
    for (;;) {
      var step = await reader.read();
      if (step.done) break;
      var chunk = step.value instanceof Uint8Array
        ? step.value
        : new Uint8Array(step.value);
      chunks.push(chunk);
      received += chunk.byteLength;
      if (onProgress) onProgress(received, contentLength, false);
    }
    var out = new Uint8Array(received);
    var offset = 0;
    for (var i = 0; i < chunks.length; i++) {
      out.set(chunks[i], offset);
      offset += chunks[i].byteLength;
    }
    if (onProgress) onProgress(received, contentLength || received, true);
    return out;
  }
  var bytes = new Uint8Array(await response.arrayBuffer());
  if (onProgress) {
    onProgress(bytes.byteLength, contentLength || bytes.byteLength, true);
  }
  return bytes;
}

async function fetchCachedBytes(url, onProgress) {
  if ('caches' in self) {
    var cache = await caches.open(MODEL_CACHE);
    var cached = await cache.match(url);
    if (cached) {
      var cachedBytes = new Uint8Array(await cached.arrayBuffer());
      if (onProgress) {
        onProgress(cachedBytes.byteLength, cachedBytes.byteLength, true);
      }
      return cachedBytes;
    }
    for (var attempt = 0; ; attempt++) {
      try {
        var response = await fetchResponseWithRetry(url);
        var bytes = await readResponseBytes(response, onProgress);
        try {
          await cache.put(
            url,
            new Response(bytes, {
              status: 200,
              headers: { 'content-type': 'application/octet-stream' },
            })
          );
        } catch (_) {
          // Continue even if Cache Storage quota is full.
        }
        return bytes;
      } catch (err) {
        if (
          (err && err.message && err.message.indexOf('Failed to fetch ') === 0) ||
          attempt >= MAX_FETCH_RETRIES
        ) {
          throw err;
        }
        await delayMs(1000 * Math.pow(2, attempt));
      }
    }
  }
  for (var fallbackAttempt = 0; ; fallbackAttempt++) {
    try {
      var fallback = await fetchResponseWithRetry(url);
      return await readResponseBytes(fallback, onProgress);
    } catch (err) {
      if (
        (err && err.message && err.message.indexOf('Failed to fetch ') === 0) ||
        fallbackAttempt >= MAX_FETCH_RETRIES
      ) {
        throw err;
      }
      await delayMs(1000 * Math.pow(2, fallbackAttempt));
    }
  }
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
  try {
    importScripts(base + 'sherpa-onnx-vad.js');
  } catch (_) {
    // Older WASM bundles without VAD fall back to whole-take offline decoding.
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

function freeVad() {
  if (vad) {
    vad.free();
    vad = null;
  }
  if (vadBuffer) {
    vadBuffer.free();
    vadBuffer = null;
  }
  loadedVadUrl = null;
  vadAttemptedUrl = null;
}

function clearActiveStream() {
  if (stream) {
    stream.free();
    stream = null;
  }
  offlineChunks = [];
  offlineSampleCount = 0;
  vadSegmentsText = [];
  if (vad) {
    vad.reset();
  }
  if (vadBuffer) {
    vadBuffer.reset();
  }
  activeSessionId = null;
}

function decodeOfflineSamples(samples) {
  if (!samples || samples.length === 0) return '';
  var offlineStream = recognizer.createStream();
  try {
    offlineStream.acceptWaveform(16000, samples);
    recognizer.decode(offlineStream);
    var offlineResult = recognizer.getResult(offlineStream);
    return (
      offlineResult && offlineResult.text ? String(offlineResult.text) : ''
    ).trim();
  } finally {
    offlineStream.free();
  }
}

function drainVadSegments(emitLive) {
  var changed = false;
  while (vad && !vad.isEmpty()) {
    var segment = vad.front();
    vad.pop();
    if (!segment || !segment.samples || segment.samples.length === 0) {
      continue;
    }
    var segText = decodeOfflineSamples(segment.samples);
    if (segText) {
      vadSegmentsText.push(segText);
      changed = true;
    }
  }
  if (changed) {
    var joined = vadSegmentsText.join(' ');
    if (joined !== lastText) {
      lastText = joined;
      if (emitLive) {
        self.postMessage({
          type: 'transcript',
          sessionId: activeSessionId,
          text: joined,
        });
      }
    }
  }
}

async function prepareVad(Module, vadModelUrl, onProgress) {
  if (
    !vadModelUrl ||
    typeof createVad !== 'function' ||
    typeof CircularBuffer !== 'function'
  ) {
    freeVad();
    vadAttemptedUrl = vadModelUrl || null;
    return;
  }
  if (vad && vadBuffer && loadedVadUrl === vadModelUrl) {
    return;
  }
  freeVad();
  vadAttemptedUrl = vadModelUrl;
  try {
    ensureDir(Module.FS, '/models');
    var vadBytes = await fetchCachedBytes(vadModelUrl, onProgress);
    Module.FS.writeFile('/models/silero_vad.onnx', vadBytes);
    var vadConfig = {
      sileroVad: {
        model: '/models/silero_vad.onnx',
        threshold: 0.5,
        minSilenceDuration: 0.5,
        minSpeechDuration: 0.25,
        maxSpeechDuration: 15,
        windowSize: VAD_WINDOW_SIZE,
      },
      tenVad: {
        model: '',
        threshold: 0.5,
        minSilenceDuration: 0.5,
        minSpeechDuration: 0.25,
        maxSpeechDuration: 15,
        windowSize: 256,
      },
      sampleRate: 16000,
      numThreads: 1,
      provider: 'cpu',
      debug: 0,
      bufferSizeInSeconds: 60,
    };
    vad = createVad(Module, vadConfig);
    vadBuffer = new CircularBuffer(30 * 16000, Module);
    loadedVadUrl = vadModelUrl;
  } catch (err) {
    console.warn('Silero VAD init failed, falling back to full-take decoding:', err);
    freeVad();
    vadAttemptedUrl = vadModelUrl;
  }
}

async function prepareRecognizer(config) {
  var Module = await ensureWasmLoaded(config.wasmBaseUrl);
  var mode = config.mode === 'offline' ? 'offline' : 'online';
  var desiredVadUrl = mode === 'offline' ? config.vadModelUrl || null : null;
  if (
    recognizer &&
    loadedModelId === config.modelId &&
    loadedMode === mode &&
    vadAttemptedUrl === desiredVadUrl
  ) {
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

  var hasVadDownload = Boolean(desiredVadUrl && !(vad && vadBuffer && loadedVadUrl === desiredVadUrl));
  var tracker = createDownloadTracker(files.length + (hasVadDownload ? 1 : 0));

  var downloaded = await Promise.all(
    files.map(function (entry, idx) {
      return fetchCachedBytes(entry[1], function (received, total, force) {
        tracker.update(idx, received, total, force);
      }).then(function (bytes) {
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
    var vadIndex = files.length;
    await prepareVad(
      Module,
      desiredVadUrl,
      hasVadDownload
        ? function (received, total, force) {
            tracker.update(vadIndex, received, total, force);
          }
        : null
    );
    var offlineTotals = tracker.totals();
    emitProgress('loading', offlineTotals.received, offlineTotals.total);
    recognizer = new OfflineRecognizer(offlineConfig, Module);
  } else {
    var onlineTotals = tracker.totals();
    emitProgress('loading', onlineTotals.received, onlineTotals.total);
    freeVad();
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
    if (vad && vadBuffer) {
      vadBuffer.push(samples);
      while (vadBuffer.size() >= VAD_WINDOW_SIZE) {
        var windowSamples = vadBuffer.get(vadBuffer.head(), VAD_WINDOW_SIZE);
        vadBuffer.pop(VAD_WINDOW_SIZE);
        vad.acceptWaveform(windowSamples);
      }
      drainVadSegments(true);
      return;
    }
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
    if (!activeSessionId) {
      clearActiveStream();
      lastText = '';
      return '';
    }
    if (vad && vadBuffer) {
      try {
        var remaining = vadBuffer.size();
        if (remaining > 0) {
          var tail = vadBuffer.get(vadBuffer.head(), remaining);
          vadBuffer.pop(remaining);
          vad.acceptWaveform(tail);
        }
        vad.flush();
        drainVadSegments(false);
        var vadFinalText = vadSegmentsText.join(' ').trim();
        lastText = vadFinalText;
        return vadFinalText;
      } finally {
        clearActiveStream();
      }
    }
    if (offlineSampleCount === 0) {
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
    try {
      var offlineText = decodeOfflineSamples(merged);
      lastText = offlineText;
      return offlineText;
    } finally {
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
