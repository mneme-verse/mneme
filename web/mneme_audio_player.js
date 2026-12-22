// Browser audio playback bridge for post-recitation WAV blobs.
(function (global) {
  'use strict';

  var nextId = 1;
  var players = new Map();

  function isAvailable() {
    return (
      typeof global.Audio === 'function' &&
      typeof global.Blob === 'function' &&
      typeof global.URL !== 'undefined' &&
      typeof global.URL.createObjectURL === 'function'
    );
  }

  function create() {
    var id = nextId++;
    players.set(id, { audio: null, url: null, cleanup: null });
    return id;
  }

  function emit(onEvent, type, audio) {
    if (typeof onEvent !== 'function') return;
    var durationMs =
      audio && Number.isFinite(audio.duration) && audio.duration > 0
        ? Math.round(audio.duration * 1000)
        : 0;
    var positionMs =
      audio && Number.isFinite(audio.currentTime) && audio.currentTime > 0
        ? Math.round(audio.currentTime * 1000)
        : 0;
    onEvent(
      JSON.stringify({
        type: type,
        positionMs: positionMs,
        durationMs: durationMs,
        paused: Boolean(audio && audio.paused),
        ended: Boolean(audio && audio.ended),
      }),
    );
  }

  function load(id, wavBytes, onEvent) {
    clear(id);
    var entry = players.get(id);
    if (!entry) {
      throw new Error('Unknown audio player id: ' + id);
    }
    var blob = new global.Blob([wavBytes], { type: 'audio/wav' });
    var url = global.URL.createObjectURL(blob);
    var audio = new global.Audio(url);
    var events = ['play', 'pause', 'timeupdate', 'ended', 'loadedmetadata', 'error'];
    var listeners = events.map(function (type) {
      var fn = function () {
        emit(onEvent, type, audio);
      };
      audio.addEventListener(type, fn);
      return { type: type, fn: fn };
    });

    entry.audio = audio;
    entry.url = url;
    entry.cleanup = function () {
      for (var i = 0; i < listeners.length; i++) {
        audio.removeEventListener(listeners[i].type, listeners[i].fn);
      }
      try {
        audio.pause();
      } catch (_) {}
      audio.src = '';
      if (global.URL && typeof global.URL.revokeObjectURL === 'function') {
        global.URL.revokeObjectURL(url);
      }
      entry.audio = null;
      entry.url = null;
      entry.cleanup = null;
    };
  }

  function play(id) {
    var entry = players.get(id);
    if (!entry || !entry.audio) return Promise.resolve();
    if (entry.audio.ended) {
      entry.audio.currentTime = 0;
    }
    return Promise.resolve(entry.audio.play());
  }

  function pause(id) {
    var entry = players.get(id);
    if (!entry || !entry.audio) return;
    entry.audio.pause();
  }

  function seek(id, positionMs) {
    var entry = players.get(id);
    if (!entry || !entry.audio) return;
    var target = Math.max(0, Number(positionMs) || 0) / 1000;
    if (Number.isFinite(entry.audio.duration) && entry.audio.duration > 0) {
      target = Math.min(target, entry.audio.duration);
    }
    entry.audio.currentTime = target;
  }

  function clear(id) {
    var entry = players.get(id);
    if (entry && entry.cleanup) {
      entry.cleanup();
    }
  }

  function dispose(id) {
    clear(id);
    players.delete(id);
  }

  global.MnemeAudioPlayer = {
    isAvailable: isAvailable,
    create: create,
    load: load,
    play: play,
    pause: pause,
    seek: seek,
    clear: clear,
    dispose: dispose,
  };
})(typeof self !== 'undefined' ? self : globalThis);
