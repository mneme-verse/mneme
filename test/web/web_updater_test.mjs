import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';

const root = path.resolve(import.meta.dirname, '..', '..');
const source = fs.readFileSync(
  path.join(root, 'web/mneme_web_updater.js'),
  'utf8',
);

function createEmitter() {
  const listeners = new Map();
  return {
    addEventListener(type, fn) {
      if (!listeners.has(type)) listeners.set(type, new Set());
      listeners.get(type).add(fn);
    },
    removeEventListener(type, fn) {
      listeners.get(type)?.delete(fn);
    },
    dispatch(type, event = {}) {
      for (const fn of listeners.get(type) ?? []) {
        fn(event);
      }
    },
  };
}

function createFakeTimers() {
  let nextId = 1;
  const timeouts = new Map();
  const intervals = new Map();
  return {
    setTimeout(fn, ms) {
      const id = nextId++;
      timeouts.set(id, { fn, ms });
      return id;
    },
    clearTimeout(id) {
      timeouts.delete(id);
    },
    setInterval(fn, ms) {
      const id = nextId++;
      intervals.set(id, { fn, ms });
      return id;
    },
    clearInterval(id) {
      intervals.delete(id);
    },
    runAllTimeouts() {
      const entries = Array.from(timeouts.entries());
      timeouts.clear();
      for (const [, entry] of entries) {
        entry.fn();
      }
    },
    runAllIntervals() {
      for (const [, entry] of Array.from(intervals.entries())) {
        entry.fn();
      }
    },
    timeoutCount: () => timeouts.size,
    intervalCount: () => intervals.size,
  };
}

function createStorage() {
  const map = new Map();
  return {
    getItem(k) {
      return map.has(k) ? map.get(k) : null;
    },
    setItem(k, v) {
      map.set(String(k), String(v));
    },
    removeItem(k) {
      map.delete(String(k));
    },
    raw: map,
  };
}

async function flushMicrotasks() {
  for (let i = 0; i < 20; i++) {
    await Promise.resolve();
  }
  await new Promise((resolve) => setImmediate(resolve));
}

function createEnv({
  metaBuildId = 'build-1',
  baseURI = 'https://mneme.pages.dev/pr-42/',
  visibilityState = 'visible',
  fetchImpl,
  registrations = [],
  initialCaches = ['flutter-app-cache', 'flutter-temp-cache', 'mneme-resources-v1-corpus'],
  skipInitialCheck = false,
  pollIntervalMs = 60000,
  minCheckGapMs = 10000,
  reloadCooldownMs = 30000,
  inputIdleMs = 3000,
  flushTimeoutMs = 500,
} = {}) {
  let now = 100000;
  let reloadCount = 0;
  const fetchCalls = [];
  const timers = createFakeTimers();
  const storage = createStorage();
  const deletedCaches = [];
  const cacheSet = new Set(initialCaches);
  const docEmitter = createEmitter();
  const winEmitter = createEmitter();

  const document = {
    baseURI,
    visibilityState,
    querySelector(selector) {
      if (selector === 'meta[name="mneme-build-id"]' && metaBuildId) {
        return {
          getAttribute(name) {
            return name === 'content' ? metaBuildId : null;
          },
        };
      }
      return null;
    },
    addEventListener: docEmitter.addEventListener,
    removeEventListener: docEmitter.removeEventListener,
  };

  const sandbox = {
    URL,
    Date,
    Math,
    JSON,
    Promise,
    Array,
    Error,
    Number,
    String,
    Boolean,
    document,
    addEventListener: winEmitter.addEventListener,
    removeEventListener: winEmitter.removeEventListener,
    __mnemeUpdaterConfig: {
      baseURI,
      pollIntervalMs,
      minCheckGapMs,
      reloadCooldownMs,
      inputIdleMs,
      flushTimeoutMs,
      skipInitialCheck,
      sessionStorage: storage,
      caches: {
        async delete(name) {
          deletedCaches.push(name);
          return cacheSet.delete(name);
        },
      },
      serviceWorker: {
        async getRegistrations() {
          return registrations;
        },
      },
      now: () => now,
      reload: () => {
        reloadCount++;
      },
      fetch: async (url, opts) => {
        fetchCalls.push({ url, opts });
        return fetchImpl(url, opts);
      },
      setTimeout: timers.setTimeout,
      clearTimeout: timers.clearTimeout,
      setInterval: timers.setInterval,
      clearInterval: timers.clearInterval,
    },
  };
  sandbox.window = sandbox;

  vm.runInNewContext(source, sandbox);

  return {
    api: sandbox.MnemeWebUpdater,
    document,
    docEmitter,
    winEmitter,
    timers,
    storage,
    cacheSet,
    deletedCaches,
    fetchCalls,
    getReloadCount: () => reloadCount,
    advanceNow: (ms) => {
      now += ms;
    },
    setNow: (val) => {
      now = val;
    },
  };
}

test('same build_id.json does not trigger reload', async () => {
  const env = createEnv({
    metaBuildId: 'build-1',
    fetchImpl: async () => ({
      ok: true,
      async json() {
        return { buildId: 'build-1' };
      },
    }),
  });

  const updated = await env.api.checkForUpdate({ force: true });
  assert.equal(updated, false);
  assert.equal(env.getReloadCount(), 0);
  assert.equal(env.fetchCalls.length, 1);
  assert.match(env.fetchCalls[0].url, /\/pr-42\/build_id\.json\?_=100000$/);
  assert.equal(env.fetchCalls[0].opts.cache, 'no-store');
  env.api.dispose();
});

test('new build_id.json flushes state, unregisters matching SW, clears only Flutter caches, and reloads', async () => {
  const unregistered = [];
  const registrations = [
    {
      scope: 'https://mneme.pages.dev/pr-42/',
      active: { scriptURL: 'https://mneme.pages.dev/pr-42/flutter_service_worker.js?v=1' },
      async unregister() {
        unregistered.push('matching');
      },
    },
    {
      scope: 'https://mneme.pages.dev/pr-99/',
      active: { scriptURL: 'https://mneme.pages.dev/pr-99/flutter_service_worker.js?v=1' },
      async unregister() {
        unregistered.push('other-pr');
      },
    },
    {
      scope: 'https://mneme.pages.dev/pr-42/',
      active: { scriptURL: 'https://mneme.pages.dev/pr-42/custom_sw.js' },
      async unregister() {
        unregistered.push('other-sw');
      },
    },
  ];

  const events = [];
  const env = createEnv({
    metaBuildId: 'build-1',
    registrations,
    fetchImpl: async () => ({
      ok: true,
      async json() {
        return { buildId: 'build-2' };
      },
    }),
  });

  env.api.setBeforeReloadHandler(async () => {
    events.push('flush-start');
    await Promise.resolve();
    events.push('flush-done');
  });

  const updated = await env.api.checkForUpdate({ force: true });
  await flushMicrotasks();

  assert.equal(updated, true);
  assert.deepEqual(events, ['flush-start', 'flush-done']);
  assert.deepEqual(unregistered, ['matching']);
  assert.deepEqual(env.deletedCaches, ['flutter-app-cache', 'flutter-temp-cache']);
  assert.equal(env.cacheSet.has('mneme-resources-v1-corpus'), true);
  assert.equal(env.getReloadCount(), 1);
  const guard = JSON.parse(env.storage.getItem('mneme.web_updater.last_reload'));
  assert.equal(guard.buildId, 'build-2');
  assert.equal(guard.at, 100000);
  env.api.dispose();
});

test('busy gating defers reload until setBusy(false)', async () => {
  const env = createEnv({
    metaBuildId: 'build-1',
    fetchImpl: async () => ({
      ok: true,
      async json() {
        return { buildId: 'build-2' };
      },
    }),
  });

  env.api.setBusy(true);
  await env.api.checkForUpdate({ force: true });
  await flushMicrotasks();

  assert.equal(env.api.getPendingBuildId(), 'build-2');
  assert.equal(env.getReloadCount(), 0);

  env.api.setBusy(false);
  await flushMicrotasks();
  assert.equal(env.getReloadCount(), 1);
  env.api.dispose();
});

test('input idle debounce delays reload until typing stops', async () => {
  const env = createEnv({
    metaBuildId: 'build-1',
    inputIdleMs: 3000,
    fetchImpl: async () => ({
      ok: true,
      async json() {
        return { buildId: 'build-2' };
      },
    }),
  });

  env.docEmitter.dispatch('keydown');
  await env.api.checkForUpdate({ force: true });
  await flushMicrotasks();

  assert.equal(env.getReloadCount(), 0);
  assert.equal(env.timers.timeoutCount(), 1);

  env.advanceNow(2000);
  env.docEmitter.dispatch('input');
  env.timers.runAllTimeouts();
  await flushMicrotasks();
  assert.equal(env.getReloadCount(), 0);

  env.advanceNow(3000);
  env.timers.runAllTimeouts();
  await flushMicrotasks();
  assert.equal(env.getReloadCount(), 1);
  env.api.dispose();
});

test('loop guard prevents reloading same buildId within cooldown window', async () => {
  const env = createEnv({
    metaBuildId: 'build-1',
    reloadCooldownMs: 30000,
    fetchImpl: async () => ({
      ok: true,
      async json() {
        return { buildId: 'build-2' };
      },
    }),
  });

  env.storage.setItem(
    'mneme.web_updater.last_reload',
    JSON.stringify({ buildId: 'build-2', at: 95000 }),
  );
  const first = await env.api.checkForUpdate({ force: true });
  await flushMicrotasks();
  assert.equal(first, false);
  assert.equal(env.getReloadCount(), 0);

  // After cooldown expires, reload proceeds.
  env.advanceNow(30000);
  const second = await env.api.checkForUpdate({ force: true });
  await flushMicrotasks();
  assert.equal(second, true);
  assert.equal(env.getReloadCount(), 1);
  env.api.dispose();
});

test('loop guard allows reload immediately for a different buildId', async () => {
  const env = createEnv({
    metaBuildId: 'build-1',
    reloadCooldownMs: 30000,
    fetchImpl: async () => ({
      ok: true,
      async json() {
        return { buildId: 'build-3' };
      },
    }),
  });

  env.storage.setItem(
    'mneme.web_updater.last_reload',
    JSON.stringify({ buildId: 'build-2', at: 99000 }),
  );
  const updated = await env.api.checkForUpdate({ force: true });
  await flushMicrotasks();
  assert.equal(updated, true);
  assert.equal(env.getReloadCount(), 1);
  env.api.dispose();
});

test('ignores HTTP errors, offline exceptions, and invalid JSON', async () => {
  let mode = 'http500';
  const env = createEnv({
    metaBuildId: 'build-1',
    fetchImpl: async () => {
      if (mode === 'http500') return { ok: false, status: 500 };
      if (mode === 'throw') throw new Error('offline');
      return {
        ok: true,
        async json() {
          return { invalid: true };
        },
      };
    },
  });

  assert.equal(await env.api.checkForUpdate({ force: true }), false);
  mode = 'throw';
  assert.equal(await env.api.checkForUpdate({ force: true }), false);
  mode = 'badjson';
  assert.equal(await env.api.checkForUpdate({ force: true }), false);
  assert.equal(env.getReloadCount(), 0);
  env.api.dispose();
});

test('standalone fallback fingerprints flutter_bootstrap.js without fetching build_id.json', async () => {
  let bootstrapText = '/* build v1 */';
  const env = createEnv({
    metaBuildId: null,
    baseURI: 'http://localhost:8080/',
    skipInitialCheck: true,
    fetchImpl: async (url) => {
      assert.equal(url.includes('build_id.json'), false);
      assert.match(url, /\/flutter_bootstrap\.js\?_=/);
      return {
        ok: true,
        async text() {
          return bootstrapText;
        },
      };
    },
  });

  // First check establishes baseline hash.
  assert.equal(await env.api.checkForUpdate({ force: true }), false);
  const baseline = env.api.getCurrentBuildId();
  assert.equal(typeof baseline, 'string');
  assert.equal(baseline.length, 16);
  assert.equal(env.getReloadCount(), 0);

  // Same content -> no reload.
  assert.equal(await env.api.checkForUpdate({ force: true }), false);
  assert.equal(env.getReloadCount(), 0);

  // Changed content -> reload.
  bootstrapText = '/* build v2 */';
  assert.equal(await env.api.checkForUpdate({ force: true }), true);
  await flushMicrotasks();
  assert.equal(env.getReloadCount(), 1);
  env.api.dispose();
});

test('visibilitychange, focus, online, and periodic poll obey throttle and hidden state', async () => {
  const env = createEnv({
    metaBuildId: 'build-1',
    visibilityState: 'hidden',
    minCheckGapMs: 10000,
    fetchImpl: async () => ({
      ok: true,
      async json() {
        return { buildId: 'build-1' };
      },
    }),
  });

  // Hidden tab skips periodic poll and visibilitychange.
  env.timers.runAllIntervals();
  await flushMicrotasks();
  assert.equal(env.fetchCalls.length, 0);

  env.docEmitter.dispatch('visibilitychange');
  await flushMicrotasks();
  assert.equal(env.fetchCalls.length, 0);

  // Becoming visible triggers a check.
  env.document.visibilityState = 'visible';
  env.docEmitter.dispatch('visibilitychange');
  await flushMicrotasks();
  assert.equal(env.fetchCalls.length, 1);

  // Immediate online/focus checks are throttled.
  env.winEmitter.dispatch('online');
  env.winEmitter.dispatch('focus');
  await flushMicrotasks();
  assert.equal(env.fetchCalls.length, 1);

  // After minCheckGapMs, online triggers a check.
  env.advanceNow(10000);
  env.winEmitter.dispatch('online');
  await flushMicrotasks();
  assert.equal(env.fetchCalls.length, 2);

  env.api.dispose();
  assert.equal(env.timers.intervalCount(), 0);
});

test('pagehide and flushBeforeNavigation invoke beforeReloadHandler', async () => {
  let flushCalls = 0;
  const env = createEnv({
    metaBuildId: 'build-1',
    fetchImpl: async () => ({ ok: true, async json() { return { buildId: 'build-1' }; } }),
  });
  env.api.setBeforeReloadHandler(() => {
    flushCalls++;
  });

  env.winEmitter.dispatch('pagehide');
  env.api.flushBeforeNavigation();
  assert.equal(flushCalls, 2);
  env.api.dispose();
});
