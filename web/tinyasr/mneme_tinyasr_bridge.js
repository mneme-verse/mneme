// Main-thread JS interop bridge between Flutter Web (transcribe_engine_web.dart)
// and the dedicated tinyasr WebAssembly Web Worker.
(function (global) {
  'use strict';

  var sessions = new Map();
  var nextSessionId = 1;
  var nextReqId = 1;
  var sharedWorker = null;
  var pending = new Map();
  var activeSessionId = null;
  var activePrepareProgress = null;

  function workerUrl() {
    var base = (global.document && global.document.baseURI) || 'http://localhost/';
    return new URL('tinyasr/mneme_tinyasr_worker.js', base).toString();
  }

  function ensureWorker() {
    if (sharedWorker) return sharedWorker;
    sharedWorker = new global.Worker(workerUrl());
    sharedWorker.onmessage = function (event) {
      var msg = event.data || {};
      if (msg.type === 'transcript') {
        var targetId = msg.sessionId || activeSessionId;
        if (targetId && sessions.has(targetId)) {
          sessions.get(targetId).text = msg.text || '';
        }
        return;
      }
      if (msg.type === 'progress') {
        if (activePrepareProgress) {
          try {
            activePrepareProgress(
              JSON.stringify({
                stage: msg.stage || 'downloading',
                receivedBytes: msg.receivedBytes || 0,
                totalBytes: msg.totalBytes || 0,
              })
            );
          } catch (_) {}
        }
        return;
      }
      if (msg.id && pending.has(msg.id)) {
        var entry = pending.get(msg.id);
        pending.delete(msg.id);
        if (msg.ok) {
          entry.resolve(msg);
        } else {
          entry.reject(new Error(msg.error || 'tinyasr worker error'));
        }
      }
    };
    sharedWorker.onerror = function (event) {
      var err = new Error(event.message || 'tinyasr worker crashed');
      pending.forEach(function (entry) {
        entry.reject(err);
      });
      pending.clear();
      sharedWorker = null;
    };
    return sharedWorker;
  }

  function request(payload) {
    var worker = ensureWorker();
    var id = nextReqId++;
    return new Promise(function (resolve, reject) {
      pending.set(id, { resolve: resolve, reject: reject });
      worker.postMessage(Object.assign({ id: id }, payload));
    });
  }

  function isAvailable() {
    return typeof global.Worker === 'function' && typeof global.WebAssembly === 'object';
  }

  async function prepare(configJson, onProgress) {
    var config = JSON.parse(configJson);
    var base = (global.document && global.document.baseURI) || 'http://localhost/';
    config.wasmBaseUrl = new URL(config.wasmBaseUrl || 'tinyasr/', base).toString();
    activePrepareProgress = typeof onProgress === 'function' ? onProgress : null;
    try {
      await request({ type: 'prepare', config: config });
    } finally {
      activePrepareProgress = null;
    }
    var sessionId = 'tinyasr-' + nextSessionId++;
    sessions.set(sessionId, { text: '' });
    activeSessionId = sessionId;
    return sessionId;
  }

  function begin(sessionId) {
    var session = sessions.get(sessionId);
    if (!session) return;
    session.text = '';
    activeSessionId = sessionId;
    request({ type: 'begin', sessionId: sessionId }).catch(function () {});
  }

  function setContext(sessionId, contextJson) {
    if (!sessions.has(sessionId) || !sharedWorker) return;
    var context = contextJson ? JSON.parse(contextJson) : {};
    request({
      type: 'setContext',
      sessionId: sessionId,
      context: context,
    }).catch(function () {});
  }

  function feed(sessionId, float32Pcm) {
    if (!sessions.has(sessionId) || !sharedWorker) return;
    // Copy into an independent transferable buffer so Dart's typed view is untouched.
    var copy = new Float32Array(float32Pcm.length);
    copy.set(float32Pcm);
    sharedWorker.postMessage(
      { type: 'feed', sessionId: sessionId, samples: copy },
      [copy.buffer]
    );
  }

  function getText(sessionId) {
    var session = sessions.get(sessionId);
    return session ? session.text : '';
  }

  async function finalize(sessionId) {
    var session = sessions.get(sessionId);
    if (!session) return '';
    var result = await request({ type: 'finalize', sessionId: sessionId });
    session.text = result.text || '';
    return session.text;
  }

  function dispose(sessionId) {
    sessions.delete(sessionId);
    if (activeSessionId === sessionId) {
      activeSessionId = null;
    }
    if (sharedWorker) {
      request({ type: 'dispose', sessionId: sessionId }).catch(function () {});
    }
  }

  global.MnemeTinyAsr = {
    isAvailable: isAvailable,
    prepare: prepare,
    begin: begin,
    feed: feed,
    getText: getText,
    finalize: finalize,
    setContext: setContext,
    dispose: dispose,
  };
})(typeof window !== 'undefined' ? window : globalThis);
