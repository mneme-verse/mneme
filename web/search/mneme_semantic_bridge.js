// Main-thread JS interop bridge between Flutter Web
// (semantic_search_backend_web.dart) and the dedicated semantic search Worker.
(function (global) {
  'use strict';

  var sharedWorker = null;
  var nextReqId = 1;
  var searchSeq = 0;
  var pending = new Map();

  function workerUrl() {
    var base =
      (global.document && global.document.baseURI) || 'http://localhost/';
    return new URL('search/mneme_semantic_worker.js', base).toString();
  }

  function ensureWorker() {
    if (sharedWorker) return sharedWorker;
    sharedWorker = new global.Worker(workerUrl());
    sharedWorker.onmessage = function (event) {
      var msg = event && event.data ? event.data : {};
      if (msg.id !== undefined && pending.has(msg.id)) {
        var entry = pending.get(msg.id);
        pending.delete(msg.id);
        if (msg.ok) {
          entry.resolve(msg);
        } else {
          entry.reject(new Error(msg.error || 'semantic search worker error'));
        }
      }
    };
    sharedWorker.onerror = function (event) {
      var err = new Error(
        (event && event.message) || 'semantic search worker crashed'
      );
      pending.forEach(function (entry) {
        entry.reject(err);
      });
      pending.clear();
      sharedWorker = null;
    };
    return sharedWorker;
  }

  function request(payload, isSearch) {
    var worker = ensureWorker();
    var id = nextReqId++;
    return new Promise(function (resolve, reject) {
      pending.set(id, {
        resolve: resolve,
        reject: reject,
        isSearch: Boolean(isSearch),
      });
      worker.postMessage(Object.assign({ id: id }, payload));
    });
  }

  function parseJsonArray(jsonStr) {
    if (!jsonStr) return null;
    var parsed = JSON.parse(jsonStr);
    return Array.isArray(parsed) ? parsed : null;
  }

  function isAvailable() {
    return typeof global.Worker === 'function';
  }

  async function warmUp(modelId, languagesJson) {
    if (!isAvailable()) return;
    var languages = parseJsonArray(languagesJson) || [];
    if (!modelId || languages.length === 0) return;
    await request({
      type: 'warmUp',
      modelId: modelId,
      languages: languages,
    });
  }

  async function search(
    modelId,
    query,
    languagesJson,
    limit,
    oversample,
    allowedPoemKeysJson,
    supersede
  ) {
    if (!isAvailable()) return '[]';
    var languages = parseJsonArray(languagesJson) || [];
    var allowedPoemKeys = parseJsonArray(allowedPoemKeysJson);
    var shouldSupersede = supersede !== false;

    if (shouldSupersede) {
      searchSeq++;
      pending.forEach(function (entry, id) {
        if (entry.isSearch) {
          pending.delete(id);
          entry.resolve({ ok: true, hits: [] });
        }
      });
    }

    var res = await request(
      {
        type: 'search',
        modelId: modelId,
        query: String(query || ''),
        languages: languages,
        limit: limit,
        oversample: oversample,
        allowedPoemKeys: allowedPoemKeys,
        searchSeq: shouldSupersede ? searchSeq : 0,
      },
      shouldSupersede
    );
    return JSON.stringify(res && Array.isArray(res.hits) ? res.hits : []);
  }

  function invalidate(language) {
    if (!sharedWorker) return;
    request({
      type: 'invalidate',
      language: language || null,
    }).catch(function () {});
  }

  function dispose() {
    if (sharedWorker) {
      try {
        sharedWorker.terminate();
      } catch (_) {}
      sharedWorker = null;
    }
    var err = new Error('semantic search worker disposed');
    pending.forEach(function (entry) {
      entry.reject(err);
    });
    pending.clear();
  }

  global.MnemeSemanticSearch = {
    isAvailable: isAvailable,
    warmUp: warmUp,
    search: search,
    invalidate: invalidate,
    dispose: dispose,
  };
})(typeof window !== 'undefined' ? window : globalThis);
