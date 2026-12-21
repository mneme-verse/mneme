// Dedicated Web Worker running tinyasr WebAssembly ASR with Silero VAD and
// expected-text context biasing (tinyasr_session_set_context).
//
// Downloads and caches tinyasr.wasm, the quantized model (.tzf.gz), and
// silero_vad.onnx.gz in browser Cache Storage, gunzips them via
// DecompressionStream('gzip'), and decodes 16 kHz mono float32 PCM chunks off
// the main thread.
//
// All incoming messages are serialized through `messageQueue` and tagged with
// `sessionId` so a delayed `dispose` from a finished take can never free a
// newer take's session.
'use strict';

var MODEL_CACHE = 'mneme-tinyasr-models-v1';
var MAX_FETCH_RETRIES = 3;

var wasmExports = null;
var wasmLoadedFrom = null;
var loadedModels = new Map();
var activeModelsPtr = 0;
var activeLanguage = 'en';
var activeContext = { title: '', text: '', vocabulary: [] };
var sessionPtr = 0;
var activeSessionId = null;
var committedWords = [];
var partialWords = [];
var lastText = '';
var messageQueue = Promise.resolve();

var textEncoder = new TextEncoder();
var textDecoder = new TextDecoder();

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

async function fetchCachedBytes(url) {
  if ('caches' in self) {
    var cache = await caches.open(MODEL_CACHE);
    var cached = await cache.match(url);
    if (cached) {
      return new Uint8Array(await cached.arrayBuffer());
    }
    for (var attempt = 0; ; attempt++) {
      try {
        var response = await fetchResponseWithRetry(url);
        var copy = response.clone();
        var bytes = new Uint8Array(await response.arrayBuffer());
        try {
          await cache.put(url, copy);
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
      return new Uint8Array(await fallback.arrayBuffer());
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

async function maybeGunzip(arrayBuffer) {
  var bytes = arrayBuffer instanceof Uint8Array
    ? arrayBuffer
    : new Uint8Array(arrayBuffer);
  if (bytes.length >= 2 && bytes[0] === 0x1f && bytes[1] === 0x8b) {
    var stream = new Response(bytes).body.pipeThrough(
      new DecompressionStream('gzip')
    );
    return new Uint8Array(await new Response(stream).arrayBuffer());
  }
  return bytes;
}

function mem() {
  return new Uint8Array(wasmExports.memory.buffer);
}

function putBytes(bytes) {
  var ptr = wasmExports.tinyasr_alloc(bytes.length);
  mem().set(bytes, ptr);
  return [ptr, bytes.length];
}

function putCString(str) {
  return putBytes(textEncoder.encode(str + '\0'));
}

function freeBuf(buf) {
  if (buf && buf[0]) {
    wasmExports.tinyasr_dealloc(buf[0], buf[1]);
  }
}

function readCString(ptr) {
  if (!ptr) return '';
  var m = mem();
  var end = ptr;
  while (m[end]) end++;
  return textDecoder.decode(m.subarray(ptr, end));
}

function nowSeconds() {
  return typeof performance !== 'undefined' && performance.now
    ? performance.now() / 1000
    : Date.now() / 1000;
}

async function ensureWasmLoaded(wasmBaseUrl) {
  var base = wasmBaseUrl.endsWith('/') ? wasmBaseUrl : wasmBaseUrl + '/';
  if (wasmExports && wasmLoadedFrom === base) {
    return wasmExports;
  }
  var wasmBytes = await fetchCachedBytes(base + 'tinyasr.wasm');
  var instantiated = await WebAssembly.instantiate(wasmBytes, {
    env: { now: nowSeconds },
  });
  wasmExports = instantiated.instance.exports;
  wasmLoadedFrom = base;
  loadedModels.clear();
  activeModelsPtr = 0;
  sessionPtr = 0;
  return wasmExports;
}

function freeSession() {
  if (sessionPtr && wasmExports) {
    wasmExports.tinyasr_session_free(sessionPtr);
  }
  sessionPtr = 0;
  activeSessionId = null;
  committedWords = [];
  partialWords = [];
}

function normalizeContext(ctx) {
  if (!ctx || typeof ctx !== 'object') {
    return { title: '', text: '', vocabulary: [] };
  }
  var title = typeof ctx.title === 'string' ? ctx.title.trim() : '';
  var text = typeof ctx.text === 'string' ? ctx.text.trim() : '';
  var vocab = Array.isArray(ctx.vocabulary)
    ? ctx.vocabulary.filter(function (w) {
        return typeof w === 'string' && w.trim().length > 0;
      })
    : [];
  return { title: title, text: text, vocabulary: vocab };
}

function applyContext(ptr, ctx) {
  if (!ptr || !wasmExports || !wasmExports.tinyasr_session_set_context) return;
  var normalized = normalizeContext(ctx);
  var vocabText = normalized.vocabulary.join('\n');
  var titleBuf = normalized.title ? putCString(normalized.title) : null;
  var textBuf = normalized.text ? putCString(normalized.text) : null;
  var vocabBuf = vocabText ? putCString(vocabText) : null;
  try {
    wasmExports.tinyasr_session_set_context(
      ptr,
      titleBuf ? titleBuf[0] : 0,
      textBuf ? textBuf[0] : 0,
      vocabBuf ? vocabBuf[0] : 0,
      0
    );
  } finally {
    freeBuf(titleBuf);
    freeBuf(textBuf);
    freeBuf(vocabBuf);
  }
}

function parseWords(raw) {
  if (!Array.isArray(raw)) return [];
  var out = [];
  for (var i = 0; i < raw.length; i++) {
    var entry = raw[i];
    if (!entry || typeof entry.text !== 'string' || entry.text.length === 0) {
      continue;
    }
    out.push({ text: entry.text, join: entry.join === true });
  }
  return out;
}

function formatWords(words) {
  var result = '';
  for (var i = 0; i < words.length; i++) {
    if (result.length > 0 && !words[i].join) {
      result += ' ';
    }
    result += words[i].text;
  }
  return result.trim();
}

function applyEventsJson(raw) {
  if (!raw) return;
  var events;
  try {
    events = JSON.parse(raw);
  } catch (_) {
    return;
  }
  if (!Array.isArray(events)) return;
  for (var i = 0; i < events.length; i++) {
    var ev = events[i];
    if (!ev || typeof ev !== 'object') continue;
    if (ev.type === 'commit') {
      committedWords = committedWords.concat(parseWords(ev.words));
      partialWords = [];
    } else if (ev.type === 'replace') {
      committedWords = parseWords(ev.words);
      partialWords = [];
    } else if (ev.type === 'partial') {
      partialWords = parseWords(ev.open).concat(parseWords(ev.tail));
    }
  }
}

async function prepareModels(config) {
  var exports = await ensureWasmLoaded(config.wasmBaseUrl || 'tinyasr/');
  var key = (config.modelUrl || '') + '|' + (config.vadUrl || '');
  activeLanguage = typeof config.language === 'string' && config.language
    ? config.language
    : 'en';
  activeContext = normalizeContext({
    title: config.contextTitle,
    text: config.contextText,
    vocabulary: config.vocabulary,
  });

  if (loadedModels.has(key)) {
    activeModelsPtr = loadedModels.get(key);
    return;
  }

  var downloaded = await Promise.all([
    fetchCachedBytes(config.modelUrl).then(maybeGunzip),
    fetchCachedBytes(config.vadUrl).then(maybeGunzip),
  ]);
  var modelBytes = downloaded[0];
  var vadBytes = downloaded[1];

  var modelBuf = putBytes(modelBytes);
  var vadBuf = putBytes(vadBytes);
  var errPtr = exports.tinyasr_alloc(256);
  var ptr = 0;
  try {
    ptr = exports.tinyasr_load(
      modelBuf[0],
      modelBuf[1],
      vadBuf[0],
      vadBuf[1],
      errPtr,
      256
    );
    if (!ptr) {
      var errMsg = readCString(errPtr);
      throw new Error(errMsg || 'tinyasr_load failed for ' + config.modelId);
    }
  } finally {
    freeBuf(modelBuf);
    freeBuf(vadBuf);
    exports.tinyasr_dealloc(errPtr, 256);
  }
  loadedModels.set(key, ptr);
  activeModelsPtr = ptr;
}

function beginSession(sessionId) {
  if (!activeModelsPtr || !wasmExports) {
    throw new Error('tinyasr models not prepared');
  }
  freeSession();
  var langsBuf = putCString(activeLanguage);
  var startBuf = putCString(activeLanguage);
  try {
    // Pass beam = 0 so tinyasr uses its default beam (4) and enables
    // ContextGraph biasing during full-context re-decodes.
    sessionPtr = wasmExports.tinyasr_session_new(
      activeModelsPtr,
      langsBuf[0],
      startBuf[0],
      wasmExports.tinyasr_clock(),
      0,
      0
    );
  } finally {
    freeBuf(langsBuf);
    freeBuf(startBuf);
  }
  if (!sessionPtr) {
    throw new Error('tinyasr_session_new failed');
  }
  activeSessionId = sessionId || null;
  lastText = '';
  if (
    activeContext.title ||
    activeContext.text ||
    activeContext.vocabulary.length > 0
  ) {
    applyContext(sessionPtr, activeContext);
  }
}

function updateContext(sessionId, ctx) {
  if (sessionId && activeSessionId && sessionId !== activeSessionId) {
    return;
  }
  activeContext = normalizeContext(ctx);
  if (sessionPtr) {
    applyContext(sessionPtr, activeContext);
  }
}

function feedSamples(sessionId, samples) {
  if (!sessionPtr || !samples || samples.length === 0) return;
  if (sessionId && activeSessionId && sessionId !== activeSessionId) return;
  var pcmBytes = samples.length * 4;
  var pcmPtr = wasmExports.tinyasr_alloc(pcmBytes);
  var rawEvents = '';
  try {
    new Float32Array(wasmExports.memory.buffer, pcmPtr, samples.length).set(
      samples
    );
    // tinyasr_session_push returns a session-owned const char*; do not free it.
    var evPtr = wasmExports.tinyasr_session_push(
      sessionPtr,
      pcmPtr,
      samples.length
    );
    rawEvents = readCString(evPtr);
  } finally {
    wasmExports.tinyasr_dealloc(pcmPtr, pcmBytes);
  }
  applyEventsJson(rawEvents);
  var text = formatWords(committedWords.concat(partialWords));
  if (text !== lastText) {
    lastText = text;
    self.postMessage({
      type: 'transcript',
      sessionId: activeSessionId,
      text: text,
    });
  }
}

function finalizeSession(sessionId) {
  if (!sessionPtr) return lastText;
  if (sessionId && activeSessionId && sessionId !== activeSessionId) {
    return '';
  }
  try {
    // tinyasr_session_finish returns a session-owned const char*; do not free it.
    var evPtr = wasmExports.tinyasr_session_finish(sessionPtr);
    applyEventsJson(readCString(evPtr));
    var finalText = formatWords(committedWords);
    lastText = finalText;
    self.postMessage({
      type: 'transcript',
      sessionId: activeSessionId,
      text: finalText,
    });
    return finalText;
  } finally {
    freeSession();
  }
}

function disposeSession(sessionId) {
  if (sessionId && activeSessionId && sessionId !== activeSessionId) {
    // Late dispose from an older take: never tear down the active session.
    return;
  }
  freeSession();
  lastText = '';
}

async function handleMessage(msg) {
  var id = msg.id;
  try {
    switch (msg.type) {
      case 'prepare':
        await prepareModels(msg.config);
        self.postMessage({ id: id, ok: true });
        break;
      case 'begin':
        beginSession(msg.sessionId);
        self.postMessage({ id: id, ok: true });
        break;
      case 'setContext':
        updateContext(msg.sessionId, msg.context);
        self.postMessage({ id: id, ok: true });
        break;
      case 'feed':
        feedSamples(msg.sessionId, msg.samples);
        break;
      case 'finalize':
        var finalText = finalizeSession(msg.sessionId);
        self.postMessage({ id: id, ok: true, text: finalText });
        break;
      case 'dispose':
        disposeSession(msg.sessionId);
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
