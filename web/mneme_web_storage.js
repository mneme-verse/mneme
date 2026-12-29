// Browser resource storage for Mneme Web (Cloudflare R2 corpus packs).
// Uses Cache Storage for large binary blobs, Web Crypto for SHA-256 verification,
// DecompressionStream('gzip') for fast native gunzip, and localStorage for
// synchronous launch-gate presence checks.
(function (global) {
  'use strict';

  var CACHE_PREFIX = 'mneme-resources-v1-';
  var META_PREFIX = 'mneme.resource.v1.';
  var ACTIVE_DB_PREFIX = 'mneme.activeCorpusDb.v1.';
  var activeControllers = new Map();

  function getActiveCorpusDbSync(lang) {
    try {
      return localStorage.getItem(ACTIVE_DB_PREFIX + lang);
    } catch (_) {
      return null;
    }
  }

  function setActiveCorpusDbSync(lang, dbName) {
    try {
      localStorage.setItem(ACTIVE_DB_PREFIX + lang, String(dbName));
    } catch (_) {
      // Ignore storage quota errors in restricted privacy modes.
    }
  }

  function metaKey(namespace, id) {
    return META_PREFIX + namespace + '.' + id;
  }

  function cacheRequestUrl(namespace, id) {
    return 'https://mneme.local/' + encodeURIComponent(namespace) + '/' + encodeURIComponent(id);
  }

  function toHex(buffer) {
    var bytes = new Uint8Array(buffer);
    var out = '';
    for (var i = 0; i < bytes.length; i++) {
      out += bytes[i].toString(16).padStart(2, '0');
    }
    return out;
  }

  async function sha256Hex(uint8Array) {
    var digest = await crypto.subtle.digest('SHA-256', uint8Array);
    return toHex(digest);
  }

  function hasKeySync(namespace, id) {
    try {
      return Boolean(localStorage.getItem(metaKey(namespace, id)));
    } catch (_) {
      return false;
    }
  }

  function getShaSync(namespace, id) {
    try {
      return localStorage.getItem(metaKey(namespace, id));
    } catch (_) {
      return null;
    }
  }

  function markReadySync(namespace, id, sha256) {
    try {
      localStorage.setItem(metaKey(namespace, id), String(sha256 || 'ready').toLowerCase());
    } catch (_) {
      // Ignore storage quota errors in restricted privacy modes.
    }
  }

  async function hasMatchingSha(namespace, id, expectedSha256) {
    try {
      var recorded = localStorage.getItem(metaKey(namespace, id));
      if (!recorded || recorded !== String(expectedSha256).toLowerCase()) {
        return false;
      }
      if (!('caches' in global)) {
        return true;
      }
      var cache = await caches.open(CACHE_PREFIX + namespace);
      var match = await cache.match(cacheRequestUrl(namespace, id));
      return Boolean(match);
    } catch (_) {
      return false;
    }
  }

  function abort(namespace, id) {
    var key = namespace + '/' + id;
    var controller = activeControllers.get(key);
    if (controller) {
      controller.abort();
      activeControllers.delete(key);
    }
  }

  async function remove(namespace, id) {
    abort(namespace, id);
    try {
      localStorage.removeItem(metaKey(namespace, id));
    } catch (_) {}
    if ('caches' in global) {
      try {
        var cache = await caches.open(CACHE_PREFIX + namespace);
        await cache.delete(cacheRequestUrl(namespace, id));
      } catch (_) {}
    }
  }

  var MAX_RETRIES = 3;

  function isTransientStatus(status) {
    return status === 408 || status === 429 || (status >= 500 && status < 600);
  }

  function waitWithAbort(ms, signal) {
    return new Promise(function (resolve, reject) {
      if (signal && signal.aborted) {
        var abortErr = new Error('MNEME_CANCELED');
        abortErr.name = 'AbortError';
        reject(abortErr);
        return;
      }
      var timer = setTimeout(function () {
        if (signal) signal.removeEventListener('abort', onAbort);
        resolve();
      }, ms);
      function onAbort() {
        clearTimeout(timer);
        var abortErr = new Error('MNEME_CANCELED');
        abortErr.name = 'AbortError';
        reject(abortErr);
      }
      if (signal) {
        signal.addEventListener('abort', onAbort, { once: true });
      }
    });
  }

  async function fetchOnce(url, expectedSize, signal, onProgress) {
    var response = await fetch(url, {
      mode: 'cors',
      signal: signal,
    });
    if (!response.ok) {
      var httpErr = new Error('HTTP ' + response.status + ' for ' + url);
      httpErr.httpStatus = response.status;
      throw httpErr;
    }

    var headerLen = Number(response.headers.get('content-length') || 0);
    var total = expectedSize > 0 ? expectedSize : headerLen;
    var chunks = [];
    var received = 0;

    if (response.body && response.body.getReader) {
      var reader = response.body.getReader();
      while (true) {
        var step = await reader.read();
        if (step.done) break;
        chunks.push(step.value);
        received += step.value.byteLength;
        if (typeof onProgress === 'function') {
          onProgress(received, total);
        }
      }
    } else {
      var buf = new Uint8Array(await response.arrayBuffer());
      chunks.push(buf);
      received = buf.byteLength;
      if (typeof onProgress === 'function') {
        onProgress(received, total || received);
      }
    }

    var combined = new Uint8Array(received);
    var offset = 0;
    for (var i = 0; i < chunks.length; i++) {
      combined.set(chunks[i], offset);
      offset += chunks[i].byteLength;
    }
    return { bytes: combined, received: received };
  }

  async function gunzipBytes(uint8Array) {
    if (typeof DecompressionStream === 'function') {
      var stream = new Response(uint8Array).body;
      if (stream) {
        var decompressedStream = stream.pipeThrough(new DecompressionStream('gzip'));
        var buffer = await new Response(decompressedStream).arrayBuffer();
        return new Uint8Array(buffer);
      }
    }
    return uint8Array;
  }

  async function downloadVerified(namespace, id, url, expectedSha256, expectedSize, onProgress) {
    var key = namespace + '/' + id;
    abort(namespace, id);
    var controller = new AbortController();
    activeControllers.set(key, controller);

    try {
      var transfer;
      for (var attempt = 0; ; attempt++) {
        try {
          transfer = await fetchOnce(url, expectedSize, controller.signal, onProgress);
          break;
        } catch (err) {
          if (controller.signal.aborted || (err && err.name === 'AbortError')) {
            throw err;
          }
          var status = err && err.httpStatus;
          var retryable = status ? isTransientStatus(status) : true;
          if (!retryable || attempt >= MAX_RETRIES) {
            throw err;
          }
          await waitWithAbort(1000 * Math.pow(2, attempt), controller.signal);
        }
      }

      var combined = transfer.bytes;
      var received = transfer.received;

      var actualSha = await sha256Hex(combined);
      var targetSha = String(expectedSha256).toLowerCase();
      if (actualSha !== targetSha || (expectedSize > 0 && received !== expectedSize)) {
        throw new Error('MNEME_HASH_MISMATCH:' + actualSha);
      }

      return { bytes: combined, sha256: actualSha };
    } catch (err) {
      if (err && err.name === 'AbortError') {
        throw new Error('MNEME_CANCELED');
      }
      throw err;
    } finally {
      if (activeControllers.get(key) === controller) {
        activeControllers.delete(key);
      }
    }
  }

  var persistentStorageRequested = false;

  function requestPersistentStorage() {
    if (persistentStorageRequested) {
      return Promise.resolve(false);
    }
    persistentStorageRequested = true;
    try {
      var nav = global.navigator;
      if (nav && nav.storage && typeof nav.storage.persist === 'function') {
        return Promise.resolve(nav.storage.persist()).catch(function () {
          return false;
        });
      }
    } catch (_) {
      // Ignore restricted privacy mode errors.
    }
    return Promise.resolve(false);
  }

  async function storeVerified(namespace, id, bytes, actualSha) {
    if ('caches' in global) {
      var cache = await caches.open(CACHE_PREFIX + namespace);
      await cache.put(
        cacheRequestUrl(namespace, id),
        new Response(bytes, {
          headers: {
            'Content-Type': 'application/octet-stream',
            'X-Mneme-Sha256': actualSha,
          },
        })
      );
    }
    markReadySync(namespace, id, actualSha);
    requestPersistentStorage();
  }

  async function downloadAndStore(namespace, id, url, expectedSha256, expectedSize, onProgress) {
    var verified = await downloadVerified(
      namespace,
      id,
      url,
      expectedSha256,
      expectedSize,
      onProgress
    );
    await storeVerified(namespace, id, verified.bytes, verified.sha256);
    return verified.sha256;
  }

  function isGzipBytes(uint8Array) {
    return (
      uint8Array &&
      uint8Array.length >= 2 &&
      uint8Array[0] === 0x1f &&
      uint8Array[1] === 0x8b
    );
  }

  async function downloadStoreAndGunzip(namespace, id, url, expectedSha256, expectedSize, onProgress) {
    if (await hasMatchingSha(namespace, id, expectedSha256)) {
      return readGunzipped(namespace, id);
    }
    var verified = await downloadVerified(
      namespace,
      id,
      url,
      expectedSha256,
      expectedSize,
      onProgress
    );
    await storeVerified(namespace, id, verified.bytes, verified.sha256);
    if (String(id).endsWith('.gz') || isGzipBytes(verified.bytes)) {
      return gunzipBytes(verified.bytes);
    }
    return verified.bytes;
  }

  async function readGunzipped(namespace, id) {
    if (!('caches' in global)) return null;
    var cache = await caches.open(CACHE_PREFIX + namespace);
    var match = await cache.match(cacheRequestUrl(namespace, id));
    if (!match) return null;

    if (
      String(id).endsWith('.gz') &&
      typeof DecompressionStream === 'function' &&
      match.body
    ) {
      var decompressedStream = match.body.pipeThrough(new DecompressionStream('gzip'));
      var buffer = await new Response(decompressedStream).arrayBuffer();
      return new Uint8Array(buffer);
    }
    var raw = await match.arrayBuffer();
    return new Uint8Array(raw);
  }

  global.MnemeWebStorage = {
    getActiveCorpusDbSync: getActiveCorpusDbSync,
    setActiveCorpusDbSync: setActiveCorpusDbSync,
    hasKeySync: hasKeySync,
    getShaSync: getShaSync,
    markReadySync: markReadySync,
    hasMatchingSha: hasMatchingSha,
    requestPersistentStorage: requestPersistentStorage,
    downloadAndStore: downloadAndStore,
    downloadStoreAndGunzip: downloadStoreAndGunzip,
    readGunzipped: readGunzipped,
    remove: remove,
    abort: abort,
  };
})(window);
