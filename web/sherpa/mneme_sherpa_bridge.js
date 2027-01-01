// Main-thread JS interop bridge between Flutter Web (transcribe_engine_web.dart)
// and the dedicated sherpa-onnx WebAssembly Web Worker.
(function (global) {
  'use strict';

  var sessions = new Map();
  var nextSessionId = 1;
  var nextReqId = 1;
  var sharedWorker = null;
  var pending = new Map();
  var activeSessionId = null;
  var prepareProgressListeners = [];

  function workerUrl() {
    var base = (global.document && global.document.baseURI) || 'http://localhost/';
    return new URL('sherpa/mneme_sherpa_worker.js', base).toString();
  }

  function reportSessionError(sessionId, err) {
    var message = err && err.message ? err.message : String(err);
    var session = sessionId ? sessions.get(sessionId) : null;
    if (!session) return;
    session.error = message;
    if (typeof session.onError === 'function') {
      try {
        session.onError(message);
      } catch (_) {}
    }
  }

  function ensureWorker() {
    if (sharedWorker) return sharedWorker;
    sharedWorker = new global.Worker(workerUrl());
    sharedWorker.onmessage = function (event) {
      var msg = event.data || {};
      if (msg.type === 'transcript') {
        var targetId = msg.sessionId || activeSessionId;
        if (targetId && sessions.has(targetId)) {
          var session = sessions.get(targetId);
          session.text = msg.text || '';
          session.tokens = Array.isArray(msg.tokens) ? msg.tokens : [];
          if (typeof session.onTranscript === 'function') {
            try {
              session.onTranscript(session.text);
            } catch (_) {}
          }
        }
        return;
      }
      if (msg.type === 'error') {
        reportSessionError(
          msg.sessionId || activeSessionId,
          msg.error || 'sherpa-onnx worker error'
        );
        return;
      }
      if (msg.type === 'progress') {
        if (prepareProgressListeners.length > 0) {
          var payload = JSON.stringify({
            stage: msg.stage || 'downloading',
            receivedBytes: msg.receivedBytes || 0,
            totalBytes: msg.totalBytes || 0,
          });
          var listeners = prepareProgressListeners.slice();
          for (var i = 0; i < listeners.length; i++) {
            try {
              listeners[i](payload);
            } catch (_) {}
          }
        }
        return;
      }
      if (msg.id && pending.has(msg.id)) {
        var entry = pending.get(msg.id);
        pending.delete(msg.id);
        if (msg.ok) {
          entry.resolve(msg);
        } else {
          entry.reject(new Error(msg.error || 'sherpa-onnx worker error'));
        }
      }
    };
    sharedWorker.onerror = function (event) {
      var err = new Error(event.message || 'sherpa-onnx worker crashed');
      pending.forEach(function (entry) {
        entry.reject(err);
      });
      pending.clear();
      sessions.forEach(function (session, sid) {
        session.dead = true;
        reportSessionError(sid, err);
      });
      activeSessionId = null;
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
    // Resolve relative wasmBaseUrl against the document base href so subpaths
    // like /main/ and /v0.4.0/ locate their own sherpa/ runtime assets.
    config.wasmBaseUrl = new URL(config.wasmBaseUrl || 'sherpa/', base).toString();
    var listener = typeof onProgress === 'function' ? onProgress : null;
    if (listener) {
      prepareProgressListeners.push(listener);
    }
    try {
      await request({ type: 'prepare', config: config });
    } finally {
      if (listener) {
        var idx = prepareProgressListeners.indexOf(listener);
        if (idx >= 0) prepareProgressListeners.splice(idx, 1);
      }
    }
    var sessionId = 'sherpa-' + nextSessionId++;
    sessions.set(sessionId, {
      text: '',
      tokens: [],
      error: null,
      onTranscript: null,
      onError: null,
    });
    activeSessionId = sessionId;
    return sessionId;
  }

  function setCallbacks(sessionId, onTranscript, onError) {
    var session = sessions.get(sessionId);
    if (!session) return;
    session.onTranscript = typeof onTranscript === 'function' ? onTranscript : null;
    session.onError = typeof onError === 'function' ? onError : null;
  }

  function begin(sessionId) {
    var session = sessions.get(sessionId);
    if (!session) return;
    session.text = '';
    session.tokens = [];
    session.error = null;
    activeSessionId = sessionId;
    request({ type: 'begin', sessionId: sessionId }).catch(function (err) {
      reportSessionError(sessionId, err);
    });
  }

  function setVocabulary(sessionId, vocabJson) {
    if (!sessions.has(sessionId) || !sharedWorker) return;
    var vocabulary = vocabJson ? JSON.parse(vocabJson) : [];
    request({
      type: 'setVocabulary',
      sessionId: sessionId,
      vocabulary: Array.isArray(vocabulary) ? vocabulary : [],
    }).catch(function (err) {
      reportSessionError(sessionId, err);
    });
  }

  function feed(sessionId, float32Pcm) {
    var session = sessions.get(sessionId);
    if (!session) return;
    if (session.error) {
      var pendingErr = session.error;
      session.error = null;
      throw new Error(pendingErr);
    }
    if (!sharedWorker) return;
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

  function getTokensJson(sessionId) {
    var session = sessions.get(sessionId);
    return JSON.stringify(session && Array.isArray(session.tokens) ? session.tokens : []);
  }

  async function finalize(sessionId) {
    var session = sessions.get(sessionId);
    if (!session) return '';
    var result = await request({ type: 'finalize', sessionId: sessionId });
    session.text = result.text || '';
    session.tokens = Array.isArray(result.tokens) ? result.tokens : [];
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

  global.MnemeSherpaAsr = {
    isAvailable: isAvailable,
    prepare: prepare,
    setCallbacks: setCallbacks,
    setVocabulary: setVocabulary,
    begin: begin,
    feed: feed,
    getText: getText,
    getTokensJson: getTokensJson,
    finalize: finalize,
    dispose: dispose,
  };
})(typeof window !== 'undefined' ? window : globalThis);
