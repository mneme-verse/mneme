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
var DEFAULT_VAD_CONFIG = {
  sampleRate: 16000,
  frameSize: 512,
  speechThreshold: 0.015,
  noiseFloorRatio: 2.5,
  maxNoiseFloor: 0.02,
  probThreshold: 0.5,
  probNegThreshold: 0.35,
  minSpeechFrames: 8,
  minSilenceFrames: 24,
  preRollFrames: 12,
  maxSpeechFrames: 468,
  minSpeechDuration: (8 * 512) / 16000,
  minSilenceDuration: (24 * 512) / 16000,
  maxSpeechDuration: 15,
};
var DEFAULT_OFFLINE_CONFIG = {
  maxUnboostedSegments: 3,
  maxUnboostedSamples: 45 * 16000,
  beamSize: 4,
  hotwordsScore: 0.8,
  hotwordsWordScore: 0.8,
  hotwordsPrepScore: 0.8,
  hotwordsPhraseScore: 0.8,
};
var wasmModule = null;
var wasmLoadedFrom = null;
var loadedModule = null;
var loadedTokenTable = null;
var recognizer = null;
var vad = null;
var vadBuffer = null;
var energyVad = null;
var activeVadConfig = Object.assign({}, DEFAULT_VAD_CONFIG);
var activeOfflineConfig = Object.assign({}, DEFAULT_OFFLINE_CONFIG);
var activeVocabulary = [];
var sessionVocabularies = new Map();
var encodedHotwords = '';
var loadedModelId = null;
var loadedMode = 'online';
var loadedVadUrl = null;
var loadedVadKey = '';
var vadAttemptedUrl = null;
var stream = null;
var vadSegmentsText = [];
var vadSegmentsTokens = [];
var lastTokens = [];
var offlineOffsetMs = 0;
var unboostedSegments = [];
var unboostedSamples = 0;
var activeSessionId = null;
var lastText = '';
var messageQueue = Promise.resolve();

function finiteOr(value, fallback) {
  return typeof value === 'number' && Number.isFinite(value) ? value : fallback;
}

function resolveVadConfig(raw) {
  var src = raw && typeof raw === 'object' ? raw : {};
  var sampleRate = finiteOr(src.sampleRate, DEFAULT_VAD_CONFIG.sampleRate);
  var frameSize = Math.max(
    1,
    Math.round(finiteOr(src.frameSize, DEFAULT_VAD_CONFIG.frameSize))
  );
  var minSpeechFrames = Math.max(
    1,
    Math.round(finiteOr(src.minSpeechFrames, DEFAULT_VAD_CONFIG.minSpeechFrames))
  );
  var minSilenceFrames = Math.max(
    1,
    Math.round(
      finiteOr(src.minSilenceFrames, DEFAULT_VAD_CONFIG.minSilenceFrames)
    )
  );
  var preRollFrames = Math.max(
    0,
    Math.round(finiteOr(src.preRollFrames, DEFAULT_VAD_CONFIG.preRollFrames))
  );
  var maxSpeechFrames = Math.max(
    minSpeechFrames,
    Math.round(finiteOr(src.maxSpeechFrames, DEFAULT_VAD_CONFIG.maxSpeechFrames))
  );
  var minSpeechDuration = finiteOr(
    src.minSpeechDuration,
    (minSpeechFrames * frameSize) / sampleRate
  );
  var minSilenceDuration = finiteOr(
    src.minSilenceDuration,
    (minSilenceFrames * frameSize) / sampleRate
  );
  var maxSpeechDuration = finiteOr(
    src.maxSpeechDuration,
    DEFAULT_VAD_CONFIG.maxSpeechDuration
  );
  return {
    sampleRate: sampleRate,
    frameSize: frameSize,
    speechThreshold: finiteOr(
      src.speechThreshold,
      DEFAULT_VAD_CONFIG.speechThreshold
    ),
    noiseFloorRatio: finiteOr(
      src.noiseFloorRatio,
      DEFAULT_VAD_CONFIG.noiseFloorRatio
    ),
    maxNoiseFloor: finiteOr(
      src.maxNoiseFloor,
      DEFAULT_VAD_CONFIG.maxNoiseFloor
    ),
    probThreshold: finiteOr(
      src.probThreshold,
      finiteOr(src.threshold, DEFAULT_VAD_CONFIG.probThreshold)
    ),
    probNegThreshold: finiteOr(
      src.probNegThreshold,
      DEFAULT_VAD_CONFIG.probNegThreshold
    ),
    minSpeechFrames: minSpeechFrames,
    minSilenceFrames: minSilenceFrames,
    preRollFrames: preRollFrames,
    maxSpeechFrames: maxSpeechFrames,
    minSpeechDuration: minSpeechDuration,
    minSilenceDuration: minSilenceDuration,
    maxSpeechDuration: maxSpeechDuration,
  };
}

function vadConfigKey(cfg) {
  return [
    cfg.frameSize,
    cfg.probThreshold,
    cfg.minSilenceDuration,
    cfg.minSpeechDuration,
    cfg.maxSpeechDuration,
  ].join('|');
}

function resolveOfflineConfig(raw) {
  var src = raw && typeof raw === 'object' ? raw : {};
  var hotwordsScore = finiteOr(
    src.hotwordsScore,
    DEFAULT_OFFLINE_CONFIG.hotwordsScore
  );
  return {
    maxUnboostedSegments: Math.max(
      0,
      Math.round(
        finiteOr(
          src.maxUnboostedSegments,
          DEFAULT_OFFLINE_CONFIG.maxUnboostedSegments
        )
      )
    ),
    maxUnboostedSamples: Math.max(
      0,
      Math.round(
        finiteOr(
          src.maxUnboostedSamples,
          DEFAULT_OFFLINE_CONFIG.maxUnboostedSamples
        )
      )
    ),
    beamSize: Math.max(
      1,
      Math.round(finiteOr(src.beamSize, DEFAULT_OFFLINE_CONFIG.beamSize))
    ),
    hotwordsScore: hotwordsScore,
    hotwordsWordScore: finiteOr(src.hotwordsWordScore, hotwordsScore),
    hotwordsPrepScore: finiteOr(src.hotwordsPrepScore, hotwordsScore),
    hotwordsPhraseScore: finiteOr(src.hotwordsPhraseScore, hotwordsScore),
  };
}

function normalizeVocabulary(raw) {
  if (!Array.isArray(raw)) return [];
  var out = [];
  for (var i = 0; i < raw.length; i++) {
    if (typeof raw[i] !== 'string') continue;
    var trimmed = raw[i].trim();
    if (trimmed.length > 0) out.push(trimmed);
  }
  return out;
}

function computeRms(samples) {
  if (!samples || samples.length === 0) return 0;
  var sum = 0;
  for (var i = 0; i < samples.length; i++) {
    var s = samples[i];
    sum += s * s;
  }
  return Math.sqrt(sum / samples.length);
}

function concatFloat32Frames(frames) {
  var total = 0;
  for (var i = 0; i < frames.length; i++) {
    total += frames[i].length;
  }
  var out = new Float32Array(total);
  var offset = 0;
  for (var j = 0; j < frames.length; j++) {
    out.set(frames[j], offset);
    offset += frames[j].length;
  }
  return out;
}

function createEnergyVad(cfg) {
  var frameSize = cfg.frameSize;
  var speechThreshold = cfg.speechThreshold;
  var noiseFloorRatio = cfg.noiseFloorRatio;
  var maxNoiseFloor = cfg.maxNoiseFloor;
  var minSpeechFrames = cfg.minSpeechFrames;
  var minSilenceFrames = cfg.minSilenceFrames;
  var preRollFrames = cfg.preRollFrames;
  var maxSpeechFrames = cfg.maxSpeechFrames;

  var pendingSamples = [];
  var preRoll = [];
  var activeFrames = [];
  var inSpeech = false;
  var voicedFrames = 0;
  var silentFrames = 0;
  var processedFrames = 0;
  var emittedAny = false;
  var noiseFloor = 0.002;

  function reset() {
    pendingSamples = [];
    preRoll = [];
    activeFrames = [];
    inSpeech = false;
    voicedFrames = 0;
    silentFrames = 0;
    processedFrames = 0;
    emittedAny = false;
    noiseFloor = 0.002;
  }

  function processFrame(frame) {
    var energy = computeRms(frame);
    var threshold = Math.max(speechThreshold, noiseFloor * noiseFloorRatio);
    var isSpeech = energy >= threshold;
    if (!inSpeech && !isSpeech) {
      var clamped = Math.min(energy, maxNoiseFloor);
      noiseFloor = noiseFloor * 0.95 + clamped * 0.05;
    }

    if (!inSpeech) {
      if (isSpeech) {
        inSpeech = true;
        voicedFrames = 1;
        silentFrames = 0;
        activeFrames = preRoll.slice();
        activeFrames.push(frame);
        preRoll = [];
      } else {
        preRoll.push(frame);
        while (preRoll.length > preRollFrames) {
          preRoll.shift();
        }
      }
      return null;
    }

    activeFrames.push(frame);
    if (isSpeech) {
      voicedFrames++;
      silentFrames = 0;
    } else {
      silentFrames++;
    }

    var pauseReached = silentFrames >= minSilenceFrames;
    var limitReached = activeFrames.length >= maxSpeechFrames;
    if (!pauseReached && !limitReached) return null;

    var segment = null;
    if (voicedFrames >= minSpeechFrames) {
      segment = concatFloat32Frames(activeFrames);
      emittedAny = true;
    }
    activeFrames = [];
    inSpeech = false;
    voicedFrames = 0;
    silentFrames = 0;
    return segment;
  }

  function accept(samples) {
    if (!samples || samples.length === 0) return [];
    for (var i = 0; i < samples.length; i++) {
      pendingSamples.push(samples[i]);
    }
    var completed = [];
    var offset = 0;
    while (pendingSamples.length - offset >= frameSize) {
      var frame = new Float32Array(frameSize);
      for (var j = 0; j < frameSize; j++) {
        frame[j] = pendingSamples[offset + j];
      }
      offset += frameSize;
      processedFrames++;
      var seg = processFrame(frame);
      if (seg) completed.push(seg);
    }
    if (offset > 0) {
      pendingSamples.splice(0, offset);
    }
    return completed;
  }

  function flush() {
    var segment = null;
    if (inSpeech) {
      if (pendingSamples.length > 0) {
        activeFrames.push(new Float32Array(pendingSamples));
      }
      if (voicedFrames >= minSpeechFrames || !emittedAny) {
        segment = concatFloat32Frames(activeFrames);
        emittedAny = true;
      }
    } else if (!emittedAny && processedFrames === 0 && pendingSamples.length > 0) {
      var tail = new Float32Array(pendingSamples);
      if (computeRms(tail) > 0) {
        segment = tail;
        emittedAny = true;
      }
    }
    reset();
    return segment;
  }

  return {
    accept: accept,
    flush: flush,
    reset: reset,
  };
}

function parseTokensTable(bytes) {
  var tokenSet = new Set();
  var maxPieceLen = 0;
  var hasWordStartMarker = false;
  var hasUpper = false;
  var hasLower = false;
  if (!bytes || bytes.length === 0 || typeof TextDecoder !== 'function') {
    return {
      tokenSet: tokenSet,
      maxPieceLen: 0,
      hasWordStartMarker: false,
      uppercaseOnly: false,
    };
  }
  var text = new TextDecoder('utf-8').decode(bytes);
  var lines = text.split(/\r?\n/);
  for (var i = 0; i < lines.length; i++) {
    var trimmed = lines[i].trim();
    if (!trimmed) continue;
    var spaceIdx = trimmed.indexOf(' ');
    var tabIdx = trimmed.indexOf('\t');
    var sepIdx = spaceIdx === -1 ? tabIdx : (tabIdx === -1 ? spaceIdx : Math.min(spaceIdx, tabIdx));
    var tok = sepIdx === -1 ? trimmed : trimmed.slice(0, sepIdx);
    if (!tok || (tok.charAt(0) === '<' && tok.charAt(tok.length - 1) === '>')) {
      continue;
    }
    tokenSet.add(tok);
    if (tok.length > maxPieceLen) maxPieceLen = tok.length;
    if (tok.charAt(0) === '\u2581') hasWordStartMarker = true;
    if (!hasUpper && /[A-ZА-ЯЁ]/.test(tok)) hasUpper = true;
    if (!hasLower && /[a-zа-яё]/.test(tok)) hasLower = true;
  }
  return {
    tokenSet: tokenSet,
    maxPieceLen: maxPieceLen,
    hasWordStartMarker: hasWordStartMarker,
    uppercaseOnly: hasUpper && !hasLower,
  };
}

function flipFirstLetter(term) {
  var trimmed = term.trim();
  if (!trimmed) return '';
  var code = trimmed.charCodeAt(0);
  var flipped = null;
  if (code >= 0x61 && code <= 0x7a) {
    flipped = String.fromCharCode(code - 32);
  } else if (code >= 0x41 && code <= 0x5a) {
    flipped = String.fromCharCode(code + 32);
  } else if (code >= 0x0410 && code <= 0x042f) {
    flipped = String.fromCharCode(code + 0x20);
  } else if (code >= 0x0430 && code <= 0x044f) {
    flipped = String.fromCharCode(code - 0x20);
  } else if (code === 0x0401) {
    flipped = String.fromCharCode(0x0451);
  } else if (code === 0x0451) {
    flipped = String.fromCharCode(0x0401);
  }
  if (!flipped) return '';
  return flipped + trimmed.slice(1);
}

function tokenizeWordToPieces(word, table) {
  var s = table.hasWordStartMarker ? '\u2581' + word : word;
  var pieces = [];
  var pos = 0;
  while (pos < s.length) {
    var maxLen = Math.min(table.maxPieceLen, s.length - pos);
    var matched = null;
    for (var len = maxLen; len >= 1; len--) {
      var cand = s.slice(pos, pos + len);
      if (table.tokenSet.has(cand)) {
        matched = cand;
        break;
      }
    }
    if (!matched) return null;
    pieces.push(matched);
    pos += matched.length;
  }
  return pieces;
}

function resolveTermHotwordScore(words, offlineCfg) {
  if (!offlineCfg) return null;
  var globalScore = finiteOr(
    offlineCfg.hotwordsScore,
    DEFAULT_OFFLINE_CONFIG.hotwordsScore
  );
  if (globalScore <= 0) return 0;
  var hasSingleChar = false;
  for (var i = 0; i < words.length; i++) {
    if (words[i].length === 1) {
      hasSingleChar = true;
      break;
    }
  }
  if (words.length > 1) {
    return hasSingleChar
      ? finiteOr(offlineCfg.hotwordsPrepScore, globalScore)
      : finiteOr(offlineCfg.hotwordsPhraseScore, globalScore);
  }
  return finiteOr(offlineCfg.hotwordsWordScore, globalScore);
}

function encodePhraseToHotwordLine(term, table, offlineCfg) {
  var words = term.split(/\s+/).filter(Boolean);
  if (words.length === 0) return null;
  var allPieces = [];
  for (var i = 0; i < words.length; i++) {
    var pieces = tokenizeWordToPieces(words[i], table);
    if (!pieces) return null;
    for (var j = 0; j < pieces.length; j++) {
      var piece = pieces[j];
      if (
        !table.tokenSet.has(piece) ||
        piece.charAt(0) === ':' ||
        piece.indexOf('/') !== -1
      ) {
        return null;
      }
      allPieces.push(piece);
    }
  }
  if (allPieces.length < 2 || allPieces[0].charAt(0) !== '\u2581') {
    return null;
  }
  var line = allPieces.join(' ');
  if (offlineCfg) {
    var targetScore = resolveTermHotwordScore(words, offlineCfg);
    if (targetScore === null || targetScore <= 0) {
      return null;
    }
    var globalScore = finiteOr(
      offlineCfg.hotwordsScore,
      DEFAULT_OFFLINE_CONFIG.hotwordsScore
    );
    if (Math.abs(targetScore - globalScore) > 1e-6) {
      line += ' :' + targetScore.toFixed(2);
    }
  }
  return line;
}

function encodeVocabularyHotwords(vocabulary, table, offlineCfg) {
  if (
    !table ||
    !table.hasWordStartMarker ||
    !Array.isArray(vocabulary) ||
    vocabulary.length === 0
  ) {
    return '';
  }
  if (
    offlineCfg &&
    finiteOr(offlineCfg.hotwordsScore, DEFAULT_OFFLINE_CONFIG.hotwordsScore) <= 0
  ) {
    return '';
  }
  var seen = new Set();
  var lines = [];
  for (var i = 0; i < vocabulary.length; i++) {
    var raw = vocabulary[i];
    if (typeof raw !== 'string') continue;
    var term = raw.trim();
    if (!term || term.indexOf('/') !== -1 || term.indexOf(':') !== -1) {
      continue;
    }
    var variants = [];
    if (table.uppercaseOnly) {
      variants.push(term.toUpperCase());
    } else {
      variants.push(term);
      var flipped = flipFirstLetter(term);
      if (flipped && flipped !== term) {
        variants.push(flipped);
      }
    }
    for (var v = 0; v < variants.length; v++) {
      var line = encodePhraseToHotwordLine(variants[v], table, offlineCfg);
      if (line && !seen.has(line)) {
        seen.add(line);
        lines.push(line);
      }
    }
  }
  return lines.join('\n');
}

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
  }
  var fallback = await fetchResponseWithRetry(url);
  return readResponseBytes(fallback, onProgress);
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
  loadedVadKey = '';
  vadAttemptedUrl = null;
}

function clearActiveStream() {
  if (stream) {
    stream.free();
    stream = null;
  }
  vadSegmentsText = [];
  vadSegmentsTokens = [];
  lastTokens = [];
  offlineOffsetMs = 0;
  unboostedSegments = [];
  unboostedSamples = 0;
  if (vad) {
    vad.reset();
  }
  if (vadBuffer) {
    vadBuffer.reset();
  }
  if (energyVad) {
    energyVad.reset();
  }
  activeSessionId = null;
}

function createOfflineStreamWithHotwords(hotwords) {
  if (
    hotwords &&
    loadedModule &&
    typeof loadedModule._SherpaOnnxCreateOfflineStreamWithHotwords === 'function' &&
    typeof OfflineStream === 'function' &&
    recognizer.handle
  ) {
    var len = loadedModule.lengthBytesUTF8(hotwords) + 1;
    var ptr = loadedModule._malloc(len);
    var handle = 0;
    try {
      loadedModule.stringToUTF8(hotwords, ptr, len);
      handle = loadedModule._SherpaOnnxCreateOfflineStreamWithHotwords(
        recognizer.handle,
        ptr
      );
    } finally {
      loadedModule._free(ptr);
    }
    if (handle) {
      return new OfflineStream(handle, loadedModule);
    }
  }
  return recognizer.createStream();
}

function createOnlineStreamWithHotwords(hotwords) {
  if (
    hotwords &&
    loadedModule &&
    typeof loadedModule._SherpaOnnxCreateOnlineStreamWithHotwords === 'function' &&
    typeof OnlineStream === 'function' &&
    recognizer.handle
  ) {
    var len = loadedModule.lengthBytesUTF8(hotwords) + 1;
    var ptr = loadedModule._malloc(len);
    var handle = 0;
    try {
      loadedModule.stringToUTF8(hotwords, ptr, len);
      handle = loadedModule._SherpaOnnxCreateOnlineStreamWithHotwords(
        recognizer.handle,
        ptr
      );
    } finally {
      loadedModule._free(ptr);
    }
    if (handle) {
      return new OnlineStream(handle, loadedModule);
    }
  }
  return recognizer.createStream();
}

function extractResultTokens(result, offsetMs) {
  if (!result || !Array.isArray(result.tokens) || !Array.isArray(result.timestamps)) {
    return [];
  }
  var count = Math.min(result.tokens.length, result.timestamps.length);
  if (count <= 0) return [];
  var base = offsetMs || 0;
  var out = [];
  for (var i = 0; i < count; i++) {
    var tok = String(result.tokens[i] || '');
    var rawT0 = Number(result.timestamps[i]);
    if (!isFinite(rawT0)) continue;
    var t0 = Math.max(0, Math.round(rawT0 * 1000) + base);
    var nextT0 = i + 1 < count ? Number(result.timestamps[i + 1]) : NaN;
    var t1 = isFinite(nextT0)
      ? Math.max(t0 + 40, Math.min(t0 + 400, Math.round(nextT0 * 1000) + base))
      : t0 + 80;
    out.push({ t: tok, t0: t0, t1: t1 });
  }
  return out;
}

function joinSegmentTokens(tokenSegments) {
  var out = [];
  var hasPrev = false;
  for (var i = 0; i < tokenSegments.length; i++) {
    var seg = tokenSegments[i];
    if (!seg || seg.length === 0) continue;
    if (hasPrev) {
      var prevEnd = out[out.length - 1].t1;
      out.push({ t: ' ', t0: prevEnd, t1: prevEnd });
    }
    for (var j = 0; j < seg.length; j++) {
      out.push(seg[j]);
    }
    hasPrev = true;
  }
  return out;
}

function decodeOfflineSamples(samples, offsetMs) {
  if (!samples || samples.length === 0) return { text: '', tokens: [] };
  var offlineStream = createOfflineStreamWithHotwords(encodedHotwords);
  try {
    offlineStream.acceptWaveform(activeVadConfig.sampleRate, samples);
    recognizer.decode(offlineStream);
    var offlineResult = recognizer.getResult(offlineStream);
    var text = (
      offlineResult && offlineResult.text ? String(offlineResult.text) : ''
    ).trim();
    var tokens = extractResultTokens(offlineResult, offsetMs || 0);
    return { text: text, tokens: tokens };
  } finally {
    offlineStream.free();
  }
}

function joinSegments(segments) {
  var out = '';
  for (var i = 0; i < segments.length; i++) {
    var seg = segments[i];
    if (!seg) continue;
    if (out.length > 0) out += ' ';
    out += seg;
  }
  return out;
}

function emitJoinedTranscript(emitLive) {
  var joined = joinSegments(vadSegmentsText);
  var joinedTokens = joinSegmentTokens(vadSegmentsTokens);
  if (joined !== lastText) {
    lastText = joined;
    lastTokens = joinedTokens;
    if (emitLive) {
      self.postMessage({
        type: 'transcript',
        sessionId: activeSessionId,
        text: joined,
        tokens: joinedTokens,
      });
    }
  }
  return joined;
}

function processOfflineSegment(samples, isFinal, startSample) {
  if (!samples || samples.length === 0) return false;
  var slotIndex = vadSegmentsText.length;
  var segOffsetMs =
    typeof startSample === 'number' && isFinite(startSample) && startSample >= 0
      ? Math.round((startSample * 1000) / activeVadConfig.sampleRate)
      : offlineOffsetMs;
  offlineOffsetMs =
    segOffsetMs + Math.round((samples.length * 1000) / activeVadConfig.sampleRate);
  vadSegmentsText.push('');
  vadSegmentsTokens.push([]);
  if (
    activeVocabulary.length === 0 &&
    !isFinal &&
    unboostedSegments.length < activeOfflineConfig.maxUnboostedSegments &&
    unboostedSamples + samples.length <= activeOfflineConfig.maxUnboostedSamples
  ) {
    var copy = new Float32Array(samples);
    unboostedSegments.push({
      slotIndex: slotIndex,
      samples: copy,
      offsetMs: segOffsetMs,
    });
    unboostedSamples += copy.length;
  }
  var decoded = decodeOfflineSamples(samples, segOffsetMs);
  vadSegmentsText[slotIndex] = decoded.text;
  vadSegmentsTokens[slotIndex] = decoded.tokens;
  return Boolean(decoded.text);
}

function drainVadSegments(emitLive, isFinal) {
  var changed = false;
  while (vad && !vad.isEmpty()) {
    var segment = vad.front();
    vad.pop();
    if (!segment || !segment.samples || segment.samples.length === 0) {
      continue;
    }
    if (processOfflineSegment(segment.samples, Boolean(isFinal), segment.start)) {
      changed = true;
    }
  }
  if (changed) {
    emitJoinedTranscript(emitLive);
  }
}

async function prepareVad(Module, vadModelUrl, vadCfg, onProgress) {
  var desiredKey = vadConfigKey(vadCfg);
  if (
    !vadModelUrl ||
    typeof createVad !== 'function' ||
    typeof CircularBuffer !== 'function'
  ) {
    freeVad();
    vadAttemptedUrl = vadModelUrl || null;
    return;
  }
  if (
    vad &&
    vadBuffer &&
    loadedVadUrl === vadModelUrl &&
    loadedVadKey === desiredKey
  ) {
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
        threshold: vadCfg.probThreshold,
        minSilenceDuration: vadCfg.minSilenceDuration,
        minSpeechDuration: vadCfg.minSpeechDuration,
        maxSpeechDuration: vadCfg.maxSpeechDuration,
        windowSize: vadCfg.frameSize,
      },
      tenVad: {
        model: '',
        threshold: vadCfg.probThreshold,
        minSilenceDuration: vadCfg.minSilenceDuration,
        minSpeechDuration: vadCfg.minSpeechDuration,
        maxSpeechDuration: vadCfg.maxSpeechDuration,
        windowSize: 256,
      },
      sampleRate: vadCfg.sampleRate,
      numThreads: 1,
      provider: 'cpu',
      debug: 0,
      bufferSizeInSeconds: 60,
    };
    vad = createVad(Module, vadConfig);
    vadBuffer = new CircularBuffer(30 * vadCfg.sampleRate, Module);
    loadedVadUrl = vadModelUrl;
    loadedVadKey = desiredKey;
  } catch (err) {
    console.warn('Silero VAD init failed, falling back to energy VAD:', err);
    freeVad();
    vadAttemptedUrl = null;
  }
}

async function prepareRecognizer(config) {
  var Module = await ensureWasmLoaded(config.wasmBaseUrl);
  var mode = config.mode === 'offline' ? 'offline' : 'online';
  var desiredVadUrl = mode === 'offline' ? config.vadModelUrl || null : null;

  activeVadConfig = resolveVadConfig(config.vad);
  activeOfflineConfig = resolveOfflineConfig(config.offline);
  activeVocabulary = normalizeVocabulary(config.vocabulary);
  var desiredVadKey = vadConfigKey(activeVadConfig);

  if (
    recognizer &&
    loadedModelId === config.modelId &&
    loadedMode === mode
  ) {
    encodedHotwords = encodeVocabularyHotwords(
      activeVocabulary,
      loadedTokenTable,
      activeOfflineConfig
    );
    if (
      mode === 'offline' &&
      (vadAttemptedUrl !== desiredVadUrl ||
        (desiredVadUrl && loadedVadUrl === desiredVadUrl && loadedVadKey !== desiredVadKey))
    ) {
      await prepareVad(Module, desiredVadUrl, activeVadConfig, null);
    }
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

  var hasVadDownload = Boolean(
    desiredVadUrl &&
      !(
        vad &&
        vadBuffer &&
        loadedVadUrl === desiredVadUrl &&
        loadedVadKey === desiredVadKey
      )
  );
  var tracker = createDownloadTracker(files.length + (hasVadDownload ? 1 : 0));

  var tokensBytes = null;
  for (var i = 0; i < files.length; i++) {
    var fileName = files[i][0];
    var fileUrl = files[i][1];
    var fileBytes = await fetchCachedBytes(
      fileUrl,
      (function (idx) {
        return function (received, total, force) {
          tracker.update(idx, received, total, force);
        };
      })(i)
    );
    if (fileName === 'tokens.txt') {
      tokensBytes = fileBytes;
    }
    Module.FS.writeFile(modelDir + '/' + fileName, fileBytes);
  }

  loadedModule = Module;
  loadedTokenTable = parseTokensTable(tokensBytes);
  encodedHotwords = encodeVocabularyHotwords(
    activeVocabulary,
    loadedTokenTable,
    activeOfflineConfig
  );

  var featureDim = Number(config.featureDim) || 80;
  var modelType = config.modelType || '';
  var supportsOfflineHotwords = Boolean(
    Module && typeof Module._SherpaOnnxCreateOfflineStreamWithHotwords === 'function'
  );
  var supportsOnlineHotwords = Boolean(
    Module && typeof Module._SherpaOnnxCreateOnlineStreamWithHotwords === 'function'
  );

  if (mode === 'offline') {
    var offlineConfig = {
      featConfig: {
        sampleRate: activeVadConfig.sampleRate,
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
      decodingMethod: supportsOfflineHotwords
        ? 'modified_beam_search'
        : 'greedy_search',
      maxActivePaths: activeOfflineConfig.beamSize,
      hotwordsScore: activeOfflineConfig.hotwordsScore,
    };
    var vadIndex = files.length;
    await prepareVad(
      Module,
      desiredVadUrl,
      activeVadConfig,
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
        sampleRate: activeVadConfig.sampleRate,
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
      decodingMethod: supportsOnlineHotwords
        ? 'modified_beam_search'
        : 'greedy_search',
      maxActivePaths: activeOfflineConfig.beamSize,
      enableEndpoint: 0,
      rule1MinTrailingSilence: 2.4,
      rule2MinTrailingSilence: 1.2,
      rule3MinUtteranceLength: 20,
      hotwordsFile: '',
      hotwordsScore: activeOfflineConfig.hotwordsScore,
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
  if (sessionId && sessionVocabularies.has(sessionId)) {
    activeVocabulary = sessionVocabularies.get(sessionId);
    encodedHotwords = encodeVocabularyHotwords(
      activeVocabulary,
      loadedTokenTable,
      activeOfflineConfig
    );
  }
  energyVad = createEnergyVad(activeVadConfig);
  if (loadedMode === 'online') {
    stream = createOnlineStreamWithHotwords(encodedHotwords);
  }
  activeSessionId = sessionId || null;
  lastText = '';
  lastTokens = [];
}

function setVocabulary(sessionId, vocabulary) {
  var normalized = normalizeVocabulary(vocabulary);
  if (sessionId) {
    sessionVocabularies.set(sessionId, normalized);
  }
  if (sessionId && activeSessionId && sessionId !== activeSessionId) {
    return;
  }
  var wasEmpty = activeVocabulary.length === 0;
  activeVocabulary = normalized;
  encodedHotwords = encodeVocabularyHotwords(
    activeVocabulary,
    loadedTokenTable,
    activeOfflineConfig
  );
  if (
    wasEmpty &&
    activeVocabulary.length > 0 &&
    loadedMode === 'offline' &&
    activeSessionId &&
    unboostedSegments.length > 0
  ) {
    var toRedecode = unboostedSegments.slice();
    unboostedSegments = [];
    unboostedSamples = 0;
    for (var i = 0; i < toRedecode.length; i++) {
      var entry = toRedecode[i];
      if (entry.slotIndex < vadSegmentsText.length) {
        var redecoded = decodeOfflineSamples(entry.samples, entry.offsetMs || 0);
        vadSegmentsText[entry.slotIndex] = redecoded.text;
        vadSegmentsTokens[entry.slotIndex] = redecoded.tokens;
      }
    }
    emitJoinedTranscript(true);
  }
}

function feedSamples(sessionId, samples) {
  if (!recognizer || !samples || samples.length === 0) return;
  if (sessionId && activeSessionId && sessionId !== activeSessionId) return;
  if (loadedMode === 'offline') {
    if (!activeSessionId) return;
    if (vad && vadBuffer) {
      var windowSize = activeVadConfig.frameSize;
      vadBuffer.push(samples);
      while (vadBuffer.size() >= windowSize) {
        var windowSamples = vadBuffer.get(vadBuffer.head(), windowSize);
        vadBuffer.pop(windowSize);
        vad.acceptWaveform(windowSamples);
      }
      drainVadSegments(true, false);
      return;
    }
    if (!energyVad) {
      energyVad = createEnergyVad(activeVadConfig);
    }
    var segments = energyVad.accept(samples);
    var changed = false;
    for (var i = 0; i < segments.length; i++) {
      if (processOfflineSegment(segments[i], false)) {
        changed = true;
      }
    }
    if (changed) {
      emitJoinedTranscript(true);
    }
    return;
  }
  if (!stream) return;
  stream.acceptWaveform(activeVadConfig.sampleRate, samples);
  while (recognizer.isReady(stream)) {
    recognizer.decode(stream);
  }
  var result = recognizer.getResult(stream);
  var text = (result && result.text ? String(result.text) : '').trim();
  if (text !== lastText) {
    lastText = text;
    lastTokens = extractResultTokens(result, 0);
    self.postMessage({
      type: 'transcript',
      sessionId: activeSessionId,
      text: text,
      tokens: lastTokens,
    });
  }
}

function finalizeStream(sessionId) {
  if (!recognizer) return { text: lastText, tokens: lastTokens };
  if (sessionId && activeSessionId && sessionId !== activeSessionId) {
    return { text: '', tokens: [] };
  }

  if (loadedMode === 'offline') {
    if (!activeSessionId) {
      clearActiveStream();
      lastText = '';
      lastTokens = [];
      return { text: '', tokens: [] };
    }
    unboostedSegments = [];
    unboostedSamples = 0;
    if (vad && vadBuffer) {
      try {
        var remaining = vadBuffer.size();
        if (remaining > 0) {
          var tail = vadBuffer.get(vadBuffer.head(), remaining);
          vadBuffer.pop(remaining);
          vad.acceptWaveform(tail);
        }
        vad.flush();
        drainVadSegments(false, true);
        var vadFinalText = joinSegments(vadSegmentsText).trim();
        var vadFinalTokens = joinSegmentTokens(vadSegmentsTokens);
        lastText = vadFinalText;
        lastTokens = vadFinalTokens;
        return { text: vadFinalText, tokens: vadFinalTokens };
      } finally {
        clearActiveStream();
      }
    }
    try {
      if (energyVad) {
        var energyTail = energyVad.flush();
        if (energyTail && energyTail.length > 0) {
          processOfflineSegment(energyTail, true);
        }
      }
      var offlineText = joinSegments(vadSegmentsText).trim();
      var offlineTokens = joinSegmentTokens(vadSegmentsTokens);
      lastText = offlineText;
      lastTokens = offlineTokens;
      return { text: offlineText, tokens: offlineTokens };
    } finally {
      clearActiveStream();
    }
  }

  if (!stream) return { text: lastText, tokens: lastTokens };
  // Append 0.6s of trailing silence so the streaming Zipformer flushes the
  // final words cleanly.
  stream.acceptWaveform(
    activeVadConfig.sampleRate,
    new Float32Array(Math.round(activeVadConfig.sampleRate * 0.6))
  );
  stream.inputFinished();
  while (recognizer.isReady(stream)) {
    recognizer.decode(stream);
  }
  var result = recognizer.getResult(stream);
  var text = (result && result.text ? String(result.text) : '').trim();
  var tokens = extractResultTokens(result, 0);
  clearActiveStream();
  lastText = text;
  lastTokens = tokens;
  return { text: text, tokens: tokens };
}

function disposeStream(sessionId) {
  if (sessionId) {
    sessionVocabularies.delete(sessionId);
  }
  if (sessionId && activeSessionId && sessionId !== activeSessionId) {
    // Late dispose from an older take: never tear down the active session.
    return;
  }
  clearActiveStream();
  lastText = '';
  lastTokens = [];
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
      case 'setVocabulary':
        setVocabulary(msg.sessionId, msg.vocabulary);
        self.postMessage({ id: id, ok: true });
        break;
      case 'feed':
        feedSamples(msg.sessionId, msg.samples);
        break;
      case 'finalize':
        var finalResult = finalizeStream(msg.sessionId);
        self.postMessage({
          id: id,
          ok: true,
          text: finalResult.text,
          tokens: finalResult.tokens,
        });
        break;
      case 'dispose':
        disposeStream(msg.sessionId);
        self.postMessage({ id: id, ok: true });
        break;
      default:
        break;
    }
  } catch (err) {
    var message = err && err.message ? err.message : String(err);
    if (id) {
      self.postMessage({
        id: id,
        ok: false,
        error: message,
      });
    } else {
      self.postMessage({
        type: 'error',
        sessionId: msg.sessionId || activeSessionId,
        error: message,
      });
    }
  }
}

self.onmessage = function (event) {
  var msg = event.data || {};
  messageQueue = messageQueue.then(function () {
    return handleMessage(msg);
  });
};
