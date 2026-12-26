// Main-thread JS interop bridge between Flutter Web
// (uccharan_phonemizer_web.dart) and the uccharan WebAssembly runtime.
(function (global) {
  'use strict';

  var wasmModule = null;
  var initPromise = null;
  var ready = false;
  var testLoader = null;

  function resolveUrl(relPath) {
    var base = (global.document && global.document.baseURI) || 'http://localhost/';
    return new URL(relPath, base).toString();
  }

  async function defaultLoadModule() {
    var jsUrl = resolveUrl('uccharan/uccharan_wasm.js');
    var wasmUrl = resolveUrl('uccharan/uccharan_wasm_bg.wasm');
    var mod = await import(jsUrl);
    if (typeof mod.default === 'function') {
      await mod.default(wasmUrl);
    }
    return mod;
  }

  var PACK_CACHE_NAME = 'mneme-uccharan-v1';

  async function defaultFetchPack(lang) {
    var url = resolveUrl('uccharan/data/' + lang + '.ucd');
    if ('caches' in global && global.caches && typeof global.caches.open === 'function') {
      try {
        var cache = await global.caches.open(PACK_CACHE_NAME);
        var cached = await cache.match(url);
        if (cached) {
          return new Uint8Array(await cached.arrayBuffer());
        }
      } catch (_) {
        // Fall through to network when Cache Storage is unavailable.
      }
    }
    var response = await global.fetch(url);
    if (!response || !response.ok) {
      throw new Error('Cannot fetch uccharan pack for ' + lang);
    }
    var bytes = new Uint8Array(await response.arrayBuffer());
    if (
      'caches' in global &&
      global.caches &&
      typeof global.caches.open === 'function' &&
      typeof global.Response === 'function'
    ) {
      try {
        var writeCache = await global.caches.open(PACK_CACHE_NAME);
        await writeCache.put(
          url,
          new global.Response(bytes, {
            headers: { 'Content-Type': 'application/octet-stream' },
          })
        );
      } catch (_) {
        // Ignore storage quota errors in restricted privacy modes.
      }
    }
    return bytes;
  }

  async function loadPacks(mod, langs) {
    var fetchPack = (testLoader && testLoader.fetchPack) || defaultFetchPack;
    for (var i = 0; i < langs.length; i++) {
      var lang = langs[i];
      if (!lang || typeof lang !== 'string') continue;
      try {
        if (typeof mod.has === 'function' && mod.has(lang)) continue;
        var bytes = await fetchPack(lang);
        if (bytes && bytes.length > 0 && typeof mod.loadPack === 'function') {
          mod.loadPack(bytes);
        }
      } catch (_) {
        // Missing optional pack falls back to rule-based or any_ascii matching.
      }
    }
  }

  function parseLangs(langsJson) {
    if (!langsJson) return [];
    try {
      var parsed = JSON.parse(langsJson);
      return Array.isArray(parsed) ? parsed : [];
    } catch (_) {
      return [];
    }
  }

  function isAvailable() {
    return true;
  }

  function isReady() {
    return ready && wasmModule !== null;
  }

  async function prepare(langsJson) {
    var langs = parseLangs(langsJson);
    if (!initPromise) {
      var loadModule = (testLoader && testLoader.loadModule) || defaultLoadModule;
      initPromise = Promise.resolve()
        .then(function () {
          return loadModule();
        })
        .then(function (mod) {
          wasmModule = mod;
          ready = true;
          return mod;
        })
        .catch(function () {
          initPromise = null;
          wasmModule = null;
          ready = false;
          return null;
        });
    }
    var mod = await initPromise;
    if (!mod) return false;
    await loadPacks(mod, langs);
    return true;
  }

  function phonemize(text, lang) {
    if (!isReady() || !text || !lang) return null;
    try {
      var out = wasmModule.render(
        String(text),
        String(lang),
        'espeak-ipa',
        'natural',
        true,
        false,
        false,
        false
      );
      if (typeof out !== 'string') return null;
      var trimmed = out.trim();
      return trimmed.length > 0 ? trimmed : null;
    } catch (_) {
      return null;
    }
  }

  function _setTestLoader(loader) {
    testLoader = loader || null;
    wasmModule = null;
    initPromise = null;
    ready = false;
  }

  global.MnemeUccharan = {
    isAvailable: isAvailable,
    isReady: isReady,
    prepare: prepare,
    phonemize: phonemize,
    _setTestLoader: _setTestLoader,
  };
})(typeof globalThis !== 'undefined' ? globalThis : this);
