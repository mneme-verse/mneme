import test from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import zlib from 'node:zlib';

const root = path.resolve(import.meta.dirname, '..', '..');
const bridgeSource = fs.readFileSync(
  path.join(root, 'web/search/mneme_semantic_bridge.js'),
  'utf8',
);
const workerSource = fs.readFileSync(
  path.join(root, 'web/search/mneme_semantic_worker.js'),
  'utf8',
);

function createMockCaches(entries = new Map(), { readDelayMs = 0 } = {}) {
  const reads = [];
  return {
    reads,
    entries,
    async open(cacheName) {
      return {
        async match(url) {
          reads.push({ cacheName, url });
          if (readDelayMs > 0) {
            await new Promise((r) => setTimeout(r, readDelayMs));
          }
          const prefix = 'https://mneme.local/';
          if (!url.startsWith(prefix)) return null;
          const rest = url.slice(prefix.length);
          const slash = rest.indexOf('/');
          const ns = decodeURIComponent(rest.slice(0, slash));
          const id = decodeURIComponent(rest.slice(slash + 1));
          const expectedCache = 'mneme-resources-v1-' + ns;
          if (cacheName !== expectedCache) return null;
          const bytes = entries.get(ns + '/' + id);
          if (!bytes) return null;
          return {
            body: {
              pipeThrough(transform) {
                if (transform && transform.kind === 'gzip') {
                  return zlib.gunzipSync(Buffer.from(bytes));
                }
                return bytes;
              },
            },
            async arrayBuffer() {
              const copy = new Uint8Array(bytes.length);
              copy.set(bytes);
              return copy.buffer;
            },
          };
        },
      };
    },
  };
}

class MockDecompressionStream {
  constructor(format) {
    this.kind = format;
  }
}

class MockResponse {
  constructor(body) {
    this._body = body;
  }
  async arrayBuffer() {
    const buf = Buffer.from(this._body);
    const out = new Uint8Array(buf.length);
    out.set(buf);
    return out.buffer;
  }
}

function createHarness({ cacheEntries = new Map(), readDelayMs = 0 } = {}) {
  const caches = createMockCaches(cacheEntries, { readDelayMs });
  const workers = [];
  let terminatedCount = 0;

  class MockWorker {
    constructor(url) {
      this.url = url;
      this.onmessage = null;
      this.onerror = null;
      this.terminated = false;
      workers.push(this);

      const workerGlobal = {
        URL,
        TextDecoder,
        WebAssembly,
        caches,
        DecompressionStream: MockDecompressionStream,
        Response: MockResponse,
        Map,
        Set,
        Promise,
        JSON,
        Math,
        Number,
        Array,
        String,
        Boolean,
        Error,
        ArrayBuffer,
        DataView,
        Uint8Array,
        Int8Array,
        Uint16Array,
        Uint32Array,
        Int32Array,
        Float32Array,
        console,
        postMessage: (msg) => {
          if (this.terminated) return;
          queueMicrotask(() => {
            if (!this.terminated && typeof this.onmessage === 'function') {
              this.onmessage({ data: msg });
            }
          });
        },
      };
      workerGlobal.self = workerGlobal;
      workerGlobal.globalThis = workerGlobal;
      vm.runInNewContext(workerSource, workerGlobal, {
        filename: 'mneme_semantic_worker.js',
      });
      this._workerGlobal = workerGlobal;
    }

    postMessage(msg) {
      if (this.terminated) return;
      queueMicrotask(() => {
        if (!this.terminated && typeof this._workerGlobal.onmessage === 'function') {
          this._workerGlobal.onmessage({ data: msg });
        }
      });
    }

    terminate() {
      this.terminated = true;
      terminatedCount++;
    }

    triggerCrash(message) {
      if (typeof this.onerror === 'function') {
        this.onerror({ message });
      }
    }
  }

  const hostGlobal = {
    URL,
    Worker: MockWorker,
    Map,
    Promise,
    JSON,
    Array,
    String,
    Boolean,
    Error,
    Object,
    console,
    document: { baseURI: 'https://mneme.example/app/' },
  };
  hostGlobal.window = hostGlobal;
  hostGlobal.globalThis = hostGlobal;
  vm.runInNewContext(bridgeSource, hostGlobal, {
    filename: 'mneme_semantic_bridge.js',
  });

  return {
    bridge: hostGlobal.MnemeSemanticSearch,
    caches,
    workers,
    getTerminatedCount: () => terminatedCount,
  };
}

function loadWorkerInternals() {
  const ctx = {
    URL,
    TextDecoder,
    WebAssembly,
    Map,
    Set,
    Promise,
    JSON,
    Math,
    Number,
    Array,
    String,
    Boolean,
    Error,
    ArrayBuffer,
    DataView,
    Uint8Array,
    Int8Array,
    Uint16Array,
    Uint32Array,
    Int32Array,
    Float32Array,
    console,
  };
  ctx.self = ctx;
  ctx.globalThis = ctx;
  vm.runInNewContext(workerSource, ctx, { filename: 'mneme_semantic_worker.js' });
  return ctx.__mnemeSemanticInternals;
}

function buildFixturesFromPython() {
  const script = `
import base64, gzip, json, sys
sys.path.insert(0, 'tool')
import build_vectors as bv

# 1. Static MNE1 (32d) + MNV1 (int8 & binary-only)
s_vocab = ['love', 'sea', 'winter', 'любовь']
s_dims = 32
s_scales = [0.01] * 4
s_weights = []
for i in range(4):
    row = [0] * s_dims
    if i in (0, 3):
        row[0] = 100
    elif i == 1:
        row[1] = 100
    else:
        row[2] = 100
    s_weights.extend(row)

mne1 = bv.encode_mne1(s_vocab, s_dims, s_scales, s_weights, lowercase=True, strip_accents=True)
s_model = bv.StaticModel.from_bytes(mne1)
mnv1_en = bv.encode_mnv1([
    ('en:love', s_model.embed('Love')),
    ('en:love', s_model.embed('love')),
    ('en:sea', s_model.embed('Sea')),
    ('en:winter', s_model.embed('Winter')),
], s_dims, include_int8_rescore=True)
mnv1_ru = bv.encode_mnv1([
    ('ru:love', s_model.embed('любовь')),
], s_dims, include_int8_rescore=True)
mnv1_bin = bv.encode_mnv1([
    ('en:sea', s_model.embed('Sea')),
    ('en:winter', [-x for x in s_model.embed('Sea')]),
], s_dims, include_int8_rescore=False)
mnv1_64 = bv.encode_mnv1([
    ('de:64', [1.0] + [0.0] * 63),
], 64, include_int8_rescore=True)

# 2. BERT MNB1 (hiddenSize=12 odd multiple of 4, intermediateSize=16, outputDims=32, numHeads=3)
h, ffn, out_dims, max_pos = 12, 16, 32, 12
b_vocab = ['[PAD]', '[UNK]', '[CLS]', '[SEP]', 'search_query', ':', 'a', 'cafe', 'love']
v = len(b_vocab)
def lin(o, i, fill):
    return {
        'scales': [0.01] * o,
        'weights': [((r * 3 + c + fill) % 7 - 3) for r in range(o) for c in range(i)],
        'bias': [0.01 * ((r % 5) - 2) for r in range(o)],
    }
layer = {
    'q': lin(h, h, 1), 'k': lin(h, h, 2), 'v': lin(h, h, 3), 'o': lin(h, h, 4),
    'attn_ln_w': [1.0] * h, 'attn_ln_b': [0.0] * h,
    'ffn_up': lin(ffn, h, 5), 'ffn_down': lin(h, ffn, 6),
    'ffn_ln_w': [1.0] * h, 'ffn_ln_b': [0.0] * h,
}
mnb1_mean = bv.encode_mnb1(
    b_vocab,
    hidden_size=h, output_dims=out_dims, intermediate_size=ffn, num_heads=3,
    max_positions=max_pos, cls_token_id=2, sep_token_id=3, unk_token_id=1,
    word_scales=[0.05] * v,
    word_weights_i8=[((r * 5 + c) % 11 - 5) for r in range(v) for c in range(h)],
    pos_embeddings=[0.01 * ((i % 7) - 3) for i in range(max_pos * h)],
    emb_ln_weight=[1.0] * h, emb_ln_bias=[0.0] * h,
    layers=[layer],
    query_prefix='search_query: ', lowercase=True, strip_accents=True, cls_pooling=False,
)
mnb1_cls = bv.encode_mnb1(
    b_vocab,
    hidden_size=h, output_dims=out_dims, intermediate_size=ffn, num_heads=3,
    max_positions=max_pos, cls_token_id=2, sep_token_id=3, unk_token_id=1,
    word_scales=[0.05] * v,
    word_weights_i8=[((r * 5 + c) % 11 - 5) for r in range(v) for c in range(h)],
    pos_embeddings=[0.01 * ((i % 7) - 3) for i in range(max_pos * h)],
    emb_ln_weight=[1.0] * h, emb_ln_bias=[0.0] * h,
    layers=[layer],
    query_prefix='', lowercase=True, strip_accents=True, cls_pooling=True,
)
b64 = lambda b: base64.b64encode(b).decode('ascii')
print(json.dumps({
    'mne1_gz': b64(gzip.compress(mne1)),
    'mnv1_en_gz': b64(gzip.compress(mnv1_en)),
    'mnv1_ru_gz': b64(gzip.compress(mnv1_ru)),
    'mnv1_bin': b64(mnv1_bin),
    'mnv1_64': b64(mnv1_64),
    'mnb1_mean': b64(mnb1_mean),
    'mnb1_cls': b64(mnb1_cls),
}))
`;
  const raw = execFileSync('python3', ['-c', script], { cwd: root, encoding: 'utf8' });
  const parsed = JSON.parse(raw);
  const toU8 = (s) => new Uint8Array(Buffer.from(s, 'base64'));
  return {
    mne1Gz: toU8(parsed.mne1_gz),
    mnv1EnGz: toU8(parsed.mnv1_en_gz),
    mnv1RuGz: toU8(parsed.mnv1_ru_gz),
    mnv1Bin: toU8(parsed.mnv1_bin),
    mnv1_64: toU8(parsed.mnv1_64),
    mnb1Mean: toU8(parsed.mnb1_mean),
    mnb1Cls: toU8(parsed.mnb1_cls),
  };
}

const fixtures = buildFixturesFromPython();

test('WASM SIMD128 validates and matches scalar JS BertEmbedder across seqLen shapes', () => {
  const internals = loadWorkerInternals();
  const wasmBytes = internals.buildLinearWasmSimd();
  assert.equal(WebAssembly.validate(wasmBytes), true);

  const simdMean = internals.parseMnb1(fixtures.mnb1Mean);
  const scalarMean = internals.parseMnb1(fixtures.mnb1Mean, { disableWasmSimd: true });
  assert.equal(simdMean.wasmSimd, true);
  assert.equal(scalarMean.wasmSimd, false);

  // seqLen >= 4 (tiled path) and non-multiple-of-4 (remainder path)
  for (const query of ['a', 'café love', 'a love a love a love', 'love']) {
    const vSimd = simdMean.embed(query);
    const vScalar = scalarMean.embed(query);
    assert.ok(vSimd && vScalar);
    assert.equal(vSimd.length, 32);
    for (let d = 0; d < 12; d++) {
      assert.ok(
        Math.abs(vSimd[d] - vScalar[d]) < 1e-5,
        `mismatch for "${query}" dim ${d}: ${vSimd[d]} vs ${vScalar[d]}`,
      );
    }
    for (let d = 12; d < 32; d++) {
      assert.equal(vSimd[d], 0);
      assert.equal(vScalar[d], 0);
    }
  }

  // CLS pooling with seqLen=3 (< 4) and seqLen=6 (4 + 2 remainder)
  const simdCls = internals.parseMnb1(fixtures.mnb1Cls);
  const scalarCls = internals.parseMnb1(fixtures.mnb1Cls, { disableWasmSimd: true });
  for (const query of ['a', 'a love café a']) {
    const vSimd = simdCls.embed(query);
    const vScalar = scalarCls.embed(query);
    assert.ok(vSimd && vScalar);
    for (let d = 0; d < 32; d++) {
      assert.ok(Math.abs(vSimd[d] - vScalar[d]) < 1e-5);
    }
  }
});

test('worker supports MNE1, MNV1 (int8, binary-only, allowedPoemKeys, dim mismatch)', () => {
  const internals = loadWorkerInternals();
  const staticModel = internals.parseMne1(zlib.gunzipSync(Buffer.from(fixtures.mne1Gz)));
  const qVec = staticModel.embed('любовь');
  assert.ok(qVec);

  const enIndex = internals.parseMnv1(zlib.gunzipSync(Buffer.from(fixtures.mnv1EnGz)));
  const hits = enIndex.search(qVec, { limit: 3 });
  assert.equal(hits[0].poemKey, 'en:love');
  assert.ok(hits[0].score > 0.95);

  const filtered = enIndex.search(qVec, {
    limit: 3,
    allowedPoemKeys: new Set(['en:winter']),
  });
  assert.deepEqual(Array.from(filtered.map((h) => h.poemKey)), ['en:winter']);

  const noneAllowed = enIndex.search(qVec, {
    limit: 3,
    allowedPoemKeys: new Set(['fr:missing']),
  });
  assert.deepEqual(Array.from(noneAllowed), []);

  // Binary-only MNV1 without int8 rescore
  const binIndex = internals.parseMnv1(fixtures.mnv1Bin);
  const seaVec = staticModel.embed('sea');
  const binHits = binIndex.search(seaVec, { limit: 2 });
  assert.equal(binHits[0].poemKey, 'en:sea');
  assert.ok(binHits[0].score > binHits[1].score);

  // Dimension mismatch returns empty
  const idx64 = internals.parseMnv1(fixtures.mnv1_64);
  assert.deepEqual(Array.from(idx64.search(seaVec, { limit: 2 })), []);

  // Exact popcount32 check including MSB bit 31
  assert.equal(internals.popcount32(0xffffffff), 32);
  assert.equal(internals.popcount32(0x80000001), 2);
  assert.equal(internals.popcount32(0), 0);
});

test('bridge warmUp, cross-lingual search, invalidate, dispose, and crash recovery', async () => {
  const entries = new Map([
    ['models/emb.bin.gz', fixtures.mne1Gz],
    ['corpora/en.vec.bin.gz', fixtures.mnv1EnGz],
    ['corpora/ru.vec.bin.gz', fixtures.mnv1RuGz],
  ]);
  const harness = createHarness({ cacheEntries: entries });
  assert.equal(harness.bridge.isAvailable(), true);

  await harness.bridge.warmUp('emb.bin.gz', JSON.stringify(['en', 'ru']));
  assert.equal(harness.workers[0].url, 'https://mneme.example/app/search/mneme_semantic_worker.js');
  const readsAfterWarm = harness.caches.reads.length;
  assert.equal(readsAfterWarm, 3);

  const hitsJson = await harness.bridge.search(
    'emb.bin.gz',
    'любовь',
    JSON.stringify(['en', 'ru']),
    5,
    200,
    null,
    true,
  );
  const hits = JSON.parse(hitsJson);
  assert.deepEqual(new Set(hits.map((h) => h.poemKey)), new Set(['en:love', 'ru:love', 'en:sea', 'en:winter']));
  assert.equal(harness.caches.reads.length, readsAfterWarm);

  // Invalidate single language reloads only that index.
  harness.bridge.invalidate('en');
  await harness.bridge.search(
    'emb.bin.gz',
    'love',
    JSON.stringify(['en', 'ru']),
    5,
    200,
    null,
    true,
  );
  assert.equal(harness.caches.reads.length, readsAfterWarm + 1);

  // Full invalidation clears model and all indexes.
  harness.bridge.invalidate(null);
  await harness.bridge.search(
    'emb.bin.gz',
    'love',
    JSON.stringify(['en']),
    2,
    200,
    JSON.stringify(['en:love']),
    true,
  );
  assert.equal(harness.caches.reads.length, readsAfterWarm + 3);

  // Crash recovery: next call spawns a fresh worker.
  harness.workers[0].triggerCrash('boom');
  const recovered = JSON.parse(
    await harness.bridge.search(
      'emb.bin.gz',
      'love',
      JSON.stringify(['en']),
      2,
      200,
      null,
      true,
    ),
  );
  assert.equal(harness.workers.length, 2);
  assert.equal(recovered[0].poemKey, 'en:love');

  harness.bridge.dispose();
  assert.equal(harness.getTerminatedCount(), 1);
});

test('bridge supersedes older in-flight searches with empty array', async () => {
  const entries = new Map([
    ['models/emb.bin.gz', fixtures.mne1Gz],
    ['corpora/en.vec.bin.gz', fixtures.mnv1EnGz],
  ]);
  const harness = createHarness({ cacheEntries: entries, readDelayMs: 25 });

  const first = harness.bridge.search(
    'emb.bin.gz',
    'winter',
    JSON.stringify(['en']),
    3,
    200,
    null,
    true,
  );
  const second = harness.bridge.search(
    'emb.bin.gz',
    'sea',
    JSON.stringify(['en']),
    3,
    200,
    null,
    true,
  );

  const [res1, res2] = await Promise.all([first, second]);
  assert.deepEqual(JSON.parse(res1), []);
  const hits2 = JSON.parse(res2);
  assert.equal(hits2[0].poemKey, 'en:sea');
  harness.bridge.dispose();
});
