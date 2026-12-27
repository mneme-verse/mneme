// Automatic web deployment updater for Mneme Web.
//
// Detects new deployments via per-build `build_id.json` when assembled by
// `tool/assemble_web_site.py` (signaled by `<meta name="mneme-build-id">`),
// or falls back to fingerprinting `flutter_bootstrap.js` in standalone builds
// (avoiding 404 console errors when `build_id.json` does not exist).
//
// Reloads only when idle (not busy recording/downloading/saving and after a
// short typing pause), flushes tab session state via `beforeReloadHandler`,
// unregisters Flutter's service worker for the current base path, and clears
// ONLY Flutter's own caches (`flutter-app-cache`, `flutter-temp-cache`) while
// preserving `mneme-resources-v1-*` corpus/model caches and `mneme-uccharan-v1`.
(function (global) {
  'use strict';

  var DEFAULT_POLL_INTERVAL_MS = 60 * 1000;
  var DEFAULT_MIN_CHECK_GAP_MS = 10 * 1000;
  var DEFAULT_RELOAD_COOLDOWN_MS = 30 * 1000;
  var DEFAULT_INPUT_IDLE_MS = 3 * 1000;
  var DEFAULT_FLUSH_TIMEOUT_MS = 500;
  var RELOAD_GUARD_KEY = 'mneme.web_updater.last_reload';
  var FLUTTER_CACHE_NAMES = ['flutter-app-cache', 'flutter-temp-cache'];

  var cfg = global.__mnemeUpdaterConfig || {};
  var pollIntervalMs =
    typeof cfg.pollIntervalMs === 'number'
      ? cfg.pollIntervalMs
      : DEFAULT_POLL_INTERVAL_MS;
  var minCheckGapMs =
    typeof cfg.minCheckGapMs === 'number'
      ? cfg.minCheckGapMs
      : DEFAULT_MIN_CHECK_GAP_MS;
  var reloadCooldownMs =
    typeof cfg.reloadCooldownMs === 'number'
      ? cfg.reloadCooldownMs
      : DEFAULT_RELOAD_COOLDOWN_MS;
  var inputIdleMs =
    typeof cfg.inputIdleMs === 'number'
      ? cfg.inputIdleMs
      : DEFAULT_INPUT_IDLE_MS;
  var flushTimeoutMs =
    typeof cfg.flushTimeoutMs === 'number'
      ? cfg.flushTimeoutMs
      : DEFAULT_FLUSH_TIMEOUT_MS;

  var fetchFn =
    typeof cfg.fetch === 'function'
      ? cfg.fetch
      : function (url, opts) {
          return global.fetch(url, opts);
        };
  var nowFn =
    typeof cfg.now === 'function'
      ? cfg.now
      : function () {
          return Date.now();
        };
  var reloadFn =
    typeof cfg.reload === 'function'
      ? cfg.reload
      : function () {
          if (global.location && typeof global.location.reload === 'function') {
            global.location.reload();
          }
        };
  var storageObj =
    'sessionStorage' in cfg ? cfg.sessionStorage : safeGetSessionStorage();
  var cachesObj = 'caches' in cfg ? cfg.caches : global.caches;
  var swContainer =
    'serviceWorker' in cfg
      ? cfg.serviceWorker
      : global.navigator && global.navigator.serviceWorker;
  var setTimeoutFn =
    typeof cfg.setTimeout === 'function' ? cfg.setTimeout : setTimeout;
  var clearTimeoutFn =
    typeof cfg.clearTimeout === 'function' ? cfg.clearTimeout : clearTimeout;
  var setIntervalFn =
    typeof cfg.setInterval === 'function' ? cfg.setInterval : setInterval;
  var clearIntervalFn =
    typeof cfg.clearInterval === 'function' ? cfg.clearInterval : clearInterval;

  function safeGetSessionStorage() {
    try {
      return global.sessionStorage || null;
    } catch (_) {
      return null;
    }
  }

  function resolveBaseUri() {
    if (typeof cfg.baseURI === 'string' && cfg.baseURI) {
      return cfg.baseURI;
    }
    if (global.document && typeof global.document.baseURI === 'string') {
      return global.document.baseURI;
    }
    if (global.location && typeof global.location.href === 'string') {
      return global.location.href;
    }
    return '';
  }

  function resolveBasePath() {
    var base = resolveBaseUri();
    if (!base) return '/';
    try {
      var parsed = new URL(base);
      var p = parsed.pathname || '/';
      return p.endsWith('/') ? p : p + '/';
    } catch (_) {
      return '/';
    }
  }

  function resolveRelativeUrl(relativePath) {
    var base = resolveBaseUri();
    try {
      return base ? new URL(relativePath, base).toString() : relativePath;
    } catch (_) {
      return relativePath;
    }
  }

  function readMetaBuildId() {
    try {
      var doc = global.document;
      if (!doc || typeof doc.querySelector !== 'function') return null;
      var meta = doc.querySelector('meta[name="mneme-build-id"]');
      var content = meta && meta.getAttribute ? meta.getAttribute('content') : null;
      return content && content.trim() ? content.trim() : null;
    } catch (_) {
      return null;
    }
  }

  // Deterministic 64-bit FNV-1a (two 32-bit halves) for standalone fallback.
  function hashText(text) {
    var h1 = 0x811c9dc5;
    var h2 = 0x01000193;
    for (var i = 0; i < text.length; i++) {
      var ch = text.charCodeAt(i);
      h1 ^= ch;
      h1 = Math.imul(h1, 0x01000193) >>> 0;
      h2 ^= ch ^ (i & 0xff);
      h2 = Math.imul(h2, 0x85ebca6b) >>> 0;
    }
    return (
      (h1 >>> 0).toString(16).padStart(8, '0') +
      (h2 >>> 0).toString(16).padStart(8, '0')
    );
  }

  function readReloadGuard() {
    if (!storageObj) return null;
    try {
      var raw = storageObj.getItem(RELOAD_GUARD_KEY);
      if (!raw) return null;
      var parsed = JSON.parse(raw);
      if (
        !parsed ||
        typeof parsed.buildId !== 'string' ||
        typeof parsed.at !== 'number'
      ) {
        return null;
      }
      return parsed;
    } catch (_) {
      return null;
    }
  }

  function writeReloadGuard(buildId) {
    if (!storageObj) return;
    try {
      storageObj.setItem(
        RELOAD_GUARD_KEY,
        JSON.stringify({ buildId: buildId, at: nowFn() }),
      );
    } catch (_) {}
  }

  var metaBuildId = readMetaBuildId();
  var useBuildIdJson = Boolean(metaBuildId);
  var currentBuildId = metaBuildId;
  var pendingBuildId = null;
  var isBusy = false;
  var beforeReloadHandler = null;
  var lastCheckAt = 0;
  var lastInputAt = 0;
  var checkInFlight = null;
  var reloadInProgress = false;
  var inputTimer = null;
  var pollTimer = null;
  var disposed = false;

  function isHidden() {
    return (
      global.document && global.document.visibilityState === 'hidden'
    );
  }

  function shouldSkipReloadForLoopGuard(targetBuildId) {
    var guard = readReloadGuard();
    if (!guard) return false;
    if (guard.buildId !== targetBuildId) return false;
    var elapsed = nowFn() - guard.at;
    return elapsed >= 0 && elapsed < reloadCooldownMs;
  }

  async function fetchRemoteBuildId() {
    var ts = nowFn();
    var targetFile = useBuildIdJson ? 'build_id.json' : 'flutter_bootstrap.js';
    var url = resolveRelativeUrl(targetFile) + '?_=' + ts;
    var response = await fetchFn(url, { cache: 'no-store' });
    if (!response || !response.ok) return null;
    if (useBuildIdJson) {
      var data = await response.json();
      if (!data || typeof data.buildId !== 'string' || !data.buildId.trim()) {
        return null;
      }
      return data.buildId.trim();
    }
    var text = await response.text();
    if (typeof text !== 'string' || !text.length) return null;
    return hashText(text);
  }

  function invokeFlushSync() {
    if (typeof beforeReloadHandler !== 'function') return null;
    try {
      return beforeReloadHandler();
    } catch (_) {
      return null;
    }
  }

  async function invokeFlushWithTimeout() {
    var result = invokeFlushSync();
    if (!result || typeof result.then !== 'function') return;
    await new Promise(function (resolve) {
      var settled = false;
      var timer = setTimeoutFn(function () {
        if (!settled) {
          settled = true;
          resolve();
        }
      }, flushTimeoutMs);
      function done() {
        if (!settled) {
          settled = true;
          clearTimeoutFn(timer);
          resolve();
        }
      }
      result.then(done, done);
    });
  }

  function scopeMatchesBasePath(scopeUrl, basePath) {
    if (!scopeUrl) return false;
    try {
      var scopePath = new URL(scopeUrl).pathname || '/';
      if (!scopePath.endsWith('/')) scopePath += '/';
      if (basePath === '/') return scopePath === '/';
      return scopePath === basePath;
    } catch (_) {
      return false;
    }
  }

  function registrationHasFlutterWorker(reg) {
    var workers = [reg && reg.active, reg && reg.waiting, reg && reg.installing];
    for (var i = 0; i < workers.length; i++) {
      var w = workers[i];
      if (
        w &&
        typeof w.scriptURL === 'string' &&
        w.scriptURL.indexOf('flutter_service_worker.js') !== -1
      ) {
        return true;
      }
    }
    return false;
  }

  async function unregisterFlutterServiceWorkers() {
    if (!swContainer || typeof swContainer.getRegistrations !== 'function') {
      return;
    }
    try {
      var basePath = resolveBasePath();
      var registrations = await swContainer.getRegistrations();
      if (!Array.isArray(registrations)) return;
      for (var i = 0; i < registrations.length; i++) {
        var reg = registrations[i];
        if (
          registrationHasFlutterWorker(reg) &&
          scopeMatchesBasePath(reg.scope, basePath) &&
          typeof reg.unregister === 'function'
        ) {
          try {
            await reg.unregister();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  async function clearFlutterCaches() {
    if (!cachesObj || typeof cachesObj.delete !== 'function') return;
    for (var i = 0; i < FLUTTER_CACHE_NAMES.length; i++) {
      try {
        await cachesObj.delete(FLUTTER_CACHE_NAMES[i]);
      } catch (_) {}
    }
  }

  function clearInputTimer() {
    if (inputTimer !== null) {
      clearTimeoutFn(inputTimer);
      inputTimer = null;
    }
  }

  function scheduleReloadAttempt() {
    if (disposed || reloadInProgress || !pendingBuildId || isBusy) return;
    if (shouldSkipReloadForLoopGuard(pendingBuildId)) {
      pendingBuildId = null;
      return;
    }
    var sinceInput = lastInputAt > 0 ? nowFn() - lastInputAt : inputIdleMs;
    if (sinceInput < inputIdleMs) {
      clearInputTimer();
      var waitMs = Math.max(0, inputIdleMs - sinceInput);
      inputTimer = setTimeoutFn(function () {
        inputTimer = null;
        scheduleReloadAttempt();
      }, waitMs);
      return;
    }
    void performReload(pendingBuildId);
  }

  async function performReload(targetBuildId) {
    if (disposed || reloadInProgress) return;
    reloadInProgress = true;
    clearInputTimer();
    try {
      await invokeFlushWithTimeout();
      await unregisterFlutterServiceWorkers();
      await clearFlutterCaches();
      writeReloadGuard(targetBuildId);
      reloadFn();
    } finally {
      // If reloadFn is a no-op (e.g. in tests or blocked navigation), leave
      // state consistent without spinning.
      pendingBuildId = null;
      reloadInProgress = false;
    }
  }

  async function checkForUpdate(options) {
    if (disposed || reloadInProgress) return false;
    var force = Boolean(options && options.force);
    if (!force && isHidden()) return false;
    var now = nowFn();
    if (!force && lastCheckAt > 0 && now - lastCheckAt < minCheckGapMs) {
      return false;
    }
    if (checkInFlight) return checkInFlight;
    lastCheckAt = now;

    checkInFlight = (async function () {
      try {
        var remoteBuildId = await fetchRemoteBuildId();
        if (!remoteBuildId || disposed) return false;
        if (!currentBuildId) {
          currentBuildId = remoteBuildId;
          return false;
        }
        if (remoteBuildId === currentBuildId) {
          pendingBuildId = null;
          return false;
        }
        if (shouldSkipReloadForLoopGuard(remoteBuildId)) {
          return false;
        }
        pendingBuildId = remoteBuildId;
        scheduleReloadAttempt();
        return true;
      } catch (_) {
        return false;
      } finally {
        checkInFlight = null;
      }
    })();

    return checkInFlight;
  }

  function setBusy(busy) {
    isBusy = Boolean(busy);
    if (!isBusy && pendingBuildId) {
      scheduleReloadAttempt();
    }
  }

  function setBeforeReloadHandler(fn) {
    beforeReloadHandler = typeof fn === 'function' ? fn : null;
  }

  function flushBeforeNavigation() {
    invokeFlushSync();
  }

  function onVisibilityChange() {
    if (!isHidden()) {
      void checkForUpdate();
    }
  }

  function onFocus() {
    void checkForUpdate();
  }

  function onOnline() {
    void checkForUpdate();
  }

  function onPageHide() {
    flushBeforeNavigation();
  }

  function onUserInput() {
    lastInputAt = nowFn();
    if (pendingBuildId && !isBusy && !reloadInProgress) {
      scheduleReloadAttempt();
    }
  }

  var doc = global.document;
  if (doc && typeof doc.addEventListener === 'function') {
    doc.addEventListener('visibilitychange', onVisibilityChange);
    doc.addEventListener('keydown', onUserInput, true);
    doc.addEventListener('input', onUserInput, true);
  }
  if (typeof global.addEventListener === 'function') {
    global.addEventListener('focus', onFocus);
    global.addEventListener('online', onOnline);
    global.addEventListener('pagehide', onPageHide);
  }

  if (pollIntervalMs > 0) {
    pollTimer = setIntervalFn(function () {
      if (!isHidden()) {
        void checkForUpdate();
      }
    }, pollIntervalMs);
  }

  // In standalone mode without meta build id, prime the initial fingerprint
  // asynchronously from flutter_bootstrap.js so subsequent polls can compare.
  if (!useBuildIdJson && !cfg.skipInitialCheck) {
    void checkForUpdate({ force: true });
  }

  function dispose() {
    disposed = true;
    clearInputTimer();
    if (pollTimer !== null) {
      clearIntervalFn(pollTimer);
      pollTimer = null;
    }
    if (doc && typeof doc.removeEventListener === 'function') {
      doc.removeEventListener('visibilitychange', onVisibilityChange);
      doc.removeEventListener('keydown', onUserInput, true);
      doc.removeEventListener('input', onUserInput, true);
    }
    if (typeof global.removeEventListener === 'function') {
      global.removeEventListener('focus', onFocus);
      global.removeEventListener('online', onOnline);
      global.removeEventListener('pagehide', onPageHide);
    }
  }

  global.MnemeWebUpdater = {
    setBusy: setBusy,
    setBeforeReloadHandler: setBeforeReloadHandler,
    flushBeforeNavigation: flushBeforeNavigation,
    checkForUpdate: checkForUpdate,
    getCurrentBuildId: function () {
      return currentBuildId;
    },
    getPendingBuildId: function () {
      return pendingBuildId;
    },
    dispose: dispose,
  };
})(window);
