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

  function workerUrl() {
    return new URL('sherpa/mneme_sherpa_worker.js', document.baseURI).toString();
  }

  function ensureWorker() {
    if (sharedWorker) return sharedWorker;
    sharedWorker = new Worker(workerUrl());
    sharedWorker.onmessage = function (event) {
      var msg = event.data || {};
      if (msg.type === 'transcript') {
        if (activeSessionId && sessions.has(activeSessionId)) {
          sessions.get(activeSessionId).text = msg.text || '';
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
    return typeof Worker === 'function' && typeof WebAssembly === 'object';
  }

  async function prepare(configJson) {
    var config = JSON.parse(configJson);
    // Resolve relative wasmBaseUrl against the document base href so subpaths
    // like /main/ and /v0.4.0/ locate their own sherpa/ runtime assets.
    config.wasmBaseUrl = new URL(config.wasmBaseUrl || 'sherpa/', document.baseURI).toString();
    await request({ type: 'prepare', config: config });
    var sessionId = 'sherpa-' + nextSessionId++;
    sessions.set(sessionId, { text: '' });
    activeSessionId = sessionId;
    return sessionId;
  }

  function begin(sessionId) {
    var session = sessions.get(sessionId);
    if (!session) return;
    session.text = '';
    activeSessionId = sessionId;
    request({ type: 'begin' }).catch(function () {});
  }

  function feed(sessionId, float32Pcm) {
    if (!sessions.has(sessionId) || !sharedWorker) return;
    // Copy into an independent transferable buffer so Dart's typed view is untouched.
    var copy = new Float32Array(float32Pcm.length);
    copy.set(float32Pcm);
    sharedWorker.postMessage({ type: 'feed', samples: copy }, [copy.buffer]);
  }

  function getText(sessionId) {
    var session = sessions.get(sessionId);
    return session ? session.text : '';
  }

  async function finalize(sessionId) {
    var session = sessions.get(sessionId);
    if (!session) return '';
    var result = await request({ type: 'finalize' });
    session.text = result.text || '';
    return session.text;
  }

  function dispose(sessionId) {
    sessions.delete(sessionId);
    if (activeSessionId === sessionId) {
      activeSessionId = null;
      if (sharedWorker) {
        request({ type: 'dispose' }).catch(function () {});
      }
    }
  }

  global.MnemeSherpaAsr = {
    isAvailable: isAvailable,
    prepare: prepare,
    begin: begin,
    feed: feed,
    getText: getText,
    finalize: finalize,
    dispose: dispose,
  };
})(window);
