import test from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import zlib from 'node:zlib';

const root = path.resolve(import.meta.dirname, '..', '..');
const source = fs.readFileSync(
  path.join(root, 'web/mneme_web_storage.js'),
  'utf8',
);

function createStorageSandbox({ fetchImpl, navigator: navMock, DecompressionStream: customDecompressionStream } = {}) {
  const localStore = new Map();
  const cacheStore = new Map();
  const events = [];
  let cacheMatchCalls = 0;
  let cachePutCalls = 0;
  let cacheDeleteCalls = 0;
  let fetchCalls = 0;

  const caches = {
    async open(name) {
      if (!cacheStore.has(name)) cacheStore.set(name, new Map());
      const bucket = cacheStore.get(name);
      return {
        async match(key) {
          cacheMatchCalls++;
          const stored = bucket.get(key);
          if (!stored) return undefined;
          return new Response(stored.bytes.slice(), { headers: stored.headers });
        },
        async put(key, response) {
          cachePutCalls++;
          events.push('cache.put');
          const buf = new Uint8Array(await response.arrayBuffer());
          const headers = {};
          response.headers.forEach((v, k) => {
            headers[k] = v;
          });
          bucket.set(key, { bytes: buf, headers });
        },
        async delete(key) {
          cacheDeleteCalls++;
          return bucket.delete(key);
        },
      };
    },
  };

  const localStorage = {
    getItem(k) {
      return localStore.has(k) ? localStore.get(k) : null;
    },
    setItem(k, v) {
      localStore.set(k, String(v));
    },
    removeItem(k) {
      localStore.delete(k);
    },
  };

  const sandbox = {
    window: null,
    localStorage,
    caches,
    navigator: navMock,
    crypto: crypto.webcrypto,
    DecompressionStream: customDecompressionStream || DecompressionStream,
    Response,
    Uint8Array,
    AbortController,
    TransformStream,
    Date,
    Map,
    Promise,
    Error,
    Number,
    String,
    Boolean,
    Math,
    setTimeout,
    clearTimeout,
    fetch: async (url, init) => {
      fetchCalls++;
      return fetchImpl(url, init);
    },
  };
  sandbox.window = sandbox;
  vm.createContext(sandbox);
  vm.runInContext(source, sandbox, { filename: 'mneme_web_storage.js' });

  return {
    storage: sandbox.MnemeWebStorage,
    events,
    stats: () => ({ fetchCalls, cacheMatchCalls, cachePutCalls, cacheDeleteCalls }),
    resetStats: () => {
      fetchCalls = 0;
      cacheMatchCalls = 0;
      cachePutCalls = 0;
      cacheDeleteCalls = 0;
    },
  };
}

function sha256(bytes) {
  return crypto.createHash('sha256').update(bytes).digest('hex');
}

test('downloadStoreAndGunzip fetches, verifies, stores, and gunzips in one pass', async () => {
  const plain = Buffer.from('Белая береза под моим окном', 'utf8');
  const gz = zlib.gzipSync(plain);
  const expectedSha = sha256(gz);

  const env = createStorageSandbox({
    fetchImpl: async () => new Response(gz, { status: 200 }),
  });

  assert.equal(env.storage.getShaSync('corpora', 'ru.shard.a75.db.gz'), null);

  const result = await env.storage.downloadStoreAndGunzip(
    'corpora',
    'ru.shard.a75.db.gz',
    'https://assets.example.com/ru.shard.a75.db.gz',
    expectedSha,
    gz.length,
    () => {},
  );

  assert.equal(Buffer.from(result).toString('utf8'), plain.toString('utf8'));
  assert.equal(
    env.storage.getShaSync('corpora', 'ru.shard.a75.db.gz'),
    expectedSha,
  );
  const s1 = env.stats();
  assert.equal(s1.fetchCalls, 1);
  assert.equal(s1.cachePutCalls, 1);
  // Fresh download skips cache.match entirely (localStorage miss + no post-put read).
  assert.equal(s1.cacheMatchCalls, 0);

  // Subsequent call hits Cache Storage with zero network fetches.
  env.resetStats();
  const cached = await env.storage.downloadStoreAndGunzip(
    'corpora',
    'ru.shard.a75.db.gz',
    'https://assets.example.com/ru.shard.a75.db.gz',
    expectedSha,
    gz.length,
    () => {},
  );
  assert.equal(Buffer.from(cached).toString('utf8'), plain.toString('utf8'));
  assert.equal(env.stats().fetchCalls, 0);

  // Cleanup removes cached blob and sync key.
  await env.storage.remove('corpora', 'ru.shard.a75.db.gz');
  assert.equal(env.storage.hasKeySync('corpora', 'ru.shard.a75.db.gz'), false);
  assert.equal(env.storage.getShaSync('corpora', 'ru.shard.a75.db.gz'), null);
  assert.equal(env.stats().cacheDeleteCalls, 1);
});

test('downloadStoreAndGunzip rejects SHA-256 mismatch without caching', async () => {
  const gz = zlib.gzipSync(Buffer.from('corrupt payload', 'utf8'));
  const env = createStorageSandbox({
    fetchImpl: async () => new Response(gz, { status: 200 }),
  });

  await assert.rejects(
    () =>
      env.storage.downloadStoreAndGunzip(
        'corpora',
        'ru.shard.bad.db.gz',
        'https://assets.example.com/ru.shard.bad.db.gz',
        '0'.repeat(64),
        gz.length,
        () => {},
      ),
    /MNEME_HASH_MISMATCH:/,
  );
  assert.equal(env.stats().cachePutCalls, 0);
  assert.equal(env.storage.hasKeySync('corpora', 'ru.shard.bad.db.gz'), false);
});

test('storeVerified requests persistent storage once and ignores rejections', async () => {
  const plain = Buffer.from('test', 'utf8');
  const expectedSha = sha256(plain);
  let persistCalls = 0;

  const env = createStorageSandbox({
    fetchImpl: async () => new Response(plain, { status: 200 }),
    navigator: {
      storage: {
        persist: () => {
          persistCalls++;
          return Promise.reject(new Error('denied'));
        },
      },
    },
  });

  await env.storage.downloadAndStore(
    'corpora',
    'a.bin',
    'https://assets.example.com/a.bin',
    expectedSha,
    plain.length,
    () => {},
  );
  await env.storage.downloadAndStore(
    'corpora',
    'b.bin',
    'https://assets.example.com/b.bin',
    expectedSha,
    plain.length,
    () => {},
  );

  assert.equal(persistCalls, 1);
  assert.equal(await env.storage.requestPersistentStorage(), false);
  assert.equal(persistCalls, 1);

  const noNavEnv = createStorageSandbox({
    fetchImpl: async () => new Response(plain, { status: 200 }),
  });
  assert.equal(await noNavEnv.storage.requestPersistentStorage(), false);
});

test('downloadStoreAndGunzip stores before gunzipping to reduce peak RAM', async () => {
  const plain = Buffer.from('sequential memory check', 'utf8');
  const gz = zlib.gzipSync(plain);
  const expectedSha = sha256(gz);
  let recordedEvents;

  class TrackingDecompressionStream extends DecompressionStream {
    constructor(format) {
      recordedEvents.push('gunzip.start');
      super(format);
    }
  }

  const env = createStorageSandbox({
    fetchImpl: async () => new Response(gz, { status: 200 }),
    DecompressionStream: TrackingDecompressionStream,
  });
  recordedEvents = env.events;

  const out = await env.storage.downloadStoreAndGunzip(
    'corpora',
    'seq.db.gz',
    'https://assets.example.com/seq.db.gz',
    expectedSha,
    gz.length,
    () => {},
  );
  assert.equal(Buffer.from(out).toString('utf8'), plain.toString('utf8'));
  assert.deepEqual(env.events, ['cache.put', 'gunzip.start']);
});

test('getActiveCorpusDbSync and setActiveCorpusDbSync persist per language', () => {
  const env = createStorageSandbox({
    fetchImpl: async () => new Response('', { status: 200 }),
  });

  assert.equal(env.storage.getActiveCorpusDbSync('ru'), null);
  env.storage.setActiveCorpusDbSync('ru', 'corpus_ru_v1_0_16_deadbeef');
  env.storage.setActiveCorpusDbSync('en', 'corpus_en_v1_0_16_cafebabe');

  assert.equal(
    env.storage.getActiveCorpusDbSync('ru'),
    'corpus_ru_v1_0_16_deadbeef',
  );
  assert.equal(
    env.storage.getActiveCorpusDbSync('en'),
    'corpus_en_v1_0_16_cafebabe',
  );
});

test('downloadStoreAndGunzip and readGunzipped return .zst bytes raw without gunzip', async () => {
  // Fake Zstd magic header + payload bytes (must NOT go through gzip stream).
  const zstPayload = new Uint8Array([0x28, 0xb5, 0x2f, 0xfd, 0x01, 0x02, 0x03]);
  const expectedSha = sha256(zstPayload);
  let gunzipCalled = false;

  class FailIfUsedDecompressionStream {
    constructor() {
      gunzipCalled = true;
      throw new Error('DecompressionStream must not be called for .zst');
    }
  }

  const env = createStorageSandbox({
    fetchImpl: async () => new Response(zstPayload, { status: 200 }),
    DecompressionStream: FailIfUsedDecompressionStream,
  });

  const downloaded = await env.storage.downloadStoreAndGunzip(
    'corpora',
    'ru.catalog.db.zst',
    'https://assets.example.com/ru.catalog.db.zst',
    expectedSha,
    zstPayload.length,
    () => {},
  );
  assert.deepEqual(Array.from(downloaded), Array.from(zstPayload));
  assert.equal(gunzipCalled, false);

  const cached = await env.storage.readGunzipped('corpora', 'ru.catalog.db.zst');
  assert.deepEqual(Array.from(cached), Array.from(zstPayload));
  assert.equal(gunzipCalled, false);
});

test('readGunzipped reports compressed-byte progress for gzip and handles missing size header', async () => {
  const plain = Buffer.alloc(64 * 1024, 'a');
  const gz = zlib.gzipSync(plain);
  const expectedSha = sha256(gz);

  const env = createStorageSandbox({
    fetchImpl: async () => new Response(gz, { status: 200 }),
  });

  await env.storage.downloadAndStore(
    'corpora',
    'ru.fts.db.gz',
    'https://assets.example.com/ru.fts.db.gz',
    expectedSha,
    gz.length,
    () => {},
  );

  const events = [];
  const out = await env.storage.readGunzipped(
    'corpora',
    'ru.fts.db.gz',
    (processed, total) => events.push([processed, total]),
  );

  assert.equal(Buffer.from(out).toString('utf8'), plain.toString('utf8'));
  assert.ok(events.length >= 2);
  assert.deepEqual(events[0], [0, gz.length]);
  assert.deepEqual(events[events.length - 1], [gz.length, gz.length]);
});

test('unmarkReadySync hides sync presence while downloadAndStore reuses cached blob', async () => {
  const plain = Buffer.from('retry extraction without redownload', 'utf8');
  const gz = zlib.gzipSync(plain);
  const expectedSha = sha256(gz);

  const env = createStorageSandbox({
    fetchImpl: async () => new Response(gz, { status: 200 }),
  });

  await env.storage.downloadAndStore(
    'corpora',
    'en.catalog.db.gz',
    'https://assets.example.com/en.catalog.db.gz',
    expectedSha,
    gz.length,
    () => {},
  );
  assert.equal(env.storage.hasKeySync('corpora', 'en.catalog.db.gz'), true);
  assert.equal(env.stats().fetchCalls, 1);

  env.storage.unmarkReadySync('corpora', 'en.catalog.db.gz');
  assert.equal(env.storage.hasKeySync('corpora', 'en.catalog.db.gz'), false);

  env.resetStats();
  const sha = await env.storage.downloadAndStore(
    'corpora',
    'en.catalog.db.gz',
    'https://assets.example.com/en.catalog.db.gz',
    expectedSha,
    gz.length,
    () => {},
  );
  assert.equal(sha, expectedSha);
  assert.equal(env.stats().fetchCalls, 0);
  assert.equal(env.storage.hasKeySync('corpora', 'en.catalog.db.gz'), true);
});

test('abort cancels active readGunzipped extraction with MNEME_CANCELED', async () => {
  const plain = Buffer.alloc(128 * 1024, 'b');
  const gz = zlib.gzipSync(plain);
  const expectedSha = sha256(gz);

  const env = createStorageSandbox({
    fetchImpl: async () => new Response(gz, { status: 200 }),
  });

  await env.storage.downloadAndStore(
    'corpora',
    'cancel.fts.db.gz',
    'https://assets.example.com/cancel.fts.db.gz',
    expectedSha,
    gz.length,
    () => {},
  );

  let aborted = false;
  await assert.rejects(
    () =>
      env.storage.readGunzipped('corpora', 'cancel.fts.db.gz', () => {
        if (!aborted) {
          aborted = true;
          env.storage.abort('corpora', 'cancel.fts.db.gz');
        }
      }),
    /MNEME_CANCELED/,
  );
  assert.equal(aborted, true);
});
