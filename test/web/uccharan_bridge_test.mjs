import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import vm from 'node:vm';

function loadBridge(extraGlobals = {}) {
  const code = readFileSync(
    new URL('../../web/uccharan/mneme_uccharan_bridge.js', import.meta.url),
    'utf8',
  );
  const context = {
    URL,
    Uint8Array,
    Promise,
    JSON,
    console,
    document: { baseURI: 'https://mneme.example/' },
    fetch: async () => {
      throw new Error('unexpected fetch');
    },
    ...extraGlobals,
  };
  context.globalThis = context;
  vm.runInNewContext(code, context);
  return context.MnemeUccharan;
}

test('bridge reports available before prepare and not ready', () => {
  const bridge = loadBridge();
  assert.equal(bridge.isAvailable(), true);
  assert.equal(bridge.isReady(), false);
  assert.equal(bridge.phonemize('Monsieur', 'fr'), null);
});

test('prepare initializes module, loads missing packs, and phonemizes', async () => {
  const loadedPacks = [];
  const bridge = loadBridge();
  bridge._setTestLoader({
    loadModule: async () => ({
      has: (lang) => lang === 'en-us',
      loadPack: (bytes) => loadedPacks.push(bytes.length),
      render: (text, lang, profile) =>
        `${profile}:${lang}:${text}`,
    }),
    fetchPack: async (lang) => {
      if (lang === 'missing') throw new Error('404');
      return new Uint8Array([1, 2, 3]);
    },
  });

  const ok = await bridge.prepare(JSON.stringify(['en-us', 'fr', 'missing']));
  assert.equal(ok, true);
  assert.equal(bridge.isReady(), true);
  assert.deepEqual(loadedPacks, [3]);
  assert.equal(bridge.phonemize('Monsieur', 'fr'), 'espeak-ipa:fr:Monsieur');
  assert.equal(bridge.phonemize('', 'fr'), null);
});

test('prepare recovers if module load fails once', async () => {
  let attempts = 0;
  const bridge = loadBridge();
  bridge._setTestLoader({
    loadModule: async () => {
      attempts++;
      if (attempts === 1) throw new Error('network error');
      return {
        has: () => true,
        render: () => 'məsjˈø',
      };
    },
    fetchPack: async () => new Uint8Array(0),
  });

  assert.equal(await bridge.prepare('["fr"]'), false);
  assert.equal(bridge.isReady(), false);
  assert.equal(await bridge.prepare('["fr"]'), true);
  assert.equal(bridge.isReady(), true);
  assert.equal(bridge.phonemize('Monsieur', 'fr'), 'məsjˈø');
});

test('phonemize returns null on thrown error or blank output', async () => {
  const bridge = loadBridge();
  bridge._setTestLoader({
    loadModule: async () => ({
      has: () => true,
      render: (text) => {
        if (text === 'boom') throw new Error('bad input');
        return '   ';
      },
    }),
  });

  await bridge.prepare('invalid-json');
  assert.equal(bridge.phonemize('boom', 'fr'), null);
  assert.equal(bridge.phonemize('empty', 'fr'), null);
});

test('defaultFetchPack caches .ucd packs in mneme-uccharan-v1 for offline reuse', async () => {
  const buckets = new Map();
  let fetchCalls = 0;
  let loadedCount = 0;

  const caches = {
    async open(name) {
      if (!buckets.has(name)) buckets.set(name, new Map());
      const bucket = buckets.get(name);
      return {
        async match(url) {
          const entry = bucket.get(url);
          if (!entry) return undefined;
          return new Response(entry.bytes.slice(), { headers: entry.headers });
        },
        async put(url, response) {
          const bytes = new Uint8Array(await response.arrayBuffer());
          bucket.set(url, { bytes, headers: {} });
        },
      };
    },
  };

  const bridge = loadBridge({
    caches,
    Response,
    fetch: async () => {
      fetchCalls++;
      return new Response(new Uint8Array([9, 8, 7]), { status: 200 });
    },
  });
  bridge._setTestLoader({
    loadModule: async () => ({
      has: () => false,
      loadPack: (bytes) => {
        if (bytes.length === 3) loadedCount++;
      },
      render: () => 'ok',
    }),
  });

  // First prepare fetches from network and persists in mneme-uccharan-v1.
  assert.equal(await bridge.prepare('["fr"]'), true);
  assert.equal(fetchCalls, 1);
  assert.equal(loadedCount, 1);
  assert.equal(buckets.has('mneme-uccharan-v1'), true);

  // Re-initialize module (simulating offline reload); must read from cache.
  bridge._setTestLoader({
    loadModule: async () => ({
      has: () => false,
      loadPack: (bytes) => {
        if (bytes.length === 3) loadedCount++;
      },
      render: () => 'ok',
    }),
  });
  assert.equal(await bridge.prepare('["fr"]'), true);
  assert.equal(fetchCalls, 1);
  assert.equal(loadedCount, 2);
});
