import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/search/bert_embedder.dart';
import 'package:mneme/search/static_embedder.dart';
import 'package:mneme/search/text_embedder.dart';
import 'package:mneme/search/vector_index.dart';

void main() {
  test(
    'Dart StaticEmbedder and VectorIndex read Python MNE1/MNV1 outputs',
    () async {
      final tempDir = Directory.systemTemp.createTempSync('mneme-py-rt-');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final modelPath = '${tempDir.path}/model.bin.gz';
      final vecPath = '${tempDir.path}/en.vec.bin.gz';
      final script =
          '''
import gzip, sys
sys.path.insert(0, 'tool')
import build_vectors as bv

vocab = ['love', 'sea', 'winter', 'любовь']
dims = 32
scales = [0.01, 0.01, 0.01, 0.01]
weights = []
for i in range(len(vocab)):
    row = [0] * dims
    if i in (0, 3):  # love & любовь share dim 0
        row[0] = 100
    elif i == 1:
        row[1] = 100
    else:
        row[2] = 100
    weights.extend(row)

mne1 = bv.encode_mne1(vocab, dims, scales, weights, lowercase=True, strip_accents=True)
with gzip.open(r'$modelPath', 'wb') as f:
    f.write(mne1)

model = bv.StaticModel.from_bytes(mne1)
entries = [
    ('en:love', model.embed('Love and love')),
    ('en:sea', model.embed('Sea')),
    ('en:winter', model.embed('Winter')),
]
mnv1 = bv.encode_mnv1(entries, dims, include_int8_rescore=True)
with gzip.open(r'$vecPath', 'wb') as f:
    f.write(mnv1)
''';

      final result = await Process.run('python3', ['-c', script]);
      expect(result.exitCode, 0, reason: '${result.stderr}');

      final modelBytes = Uint8List.fromList(
        GZipCodec().decode(File(modelPath).readAsBytesSync()),
      );
      final vecBytes = Uint8List.fromList(
        GZipCodec().decode(File(vecPath).readAsBytesSync()),
      );

      final embedder = StaticEmbedder.fromBytes(modelBytes);
      final index = VectorIndex.fromBytes(vecBytes);

      expect(embedder.dims, 32);
      expect(index.count, 3);
      expect(index.uniquePoemCount, 3);
      expect(index.hasInt8Rescore, isTrue);

      // Cross-lingual query "любовь" matches "en:love" first.
      final qVec = embedder.embed('любовь');
      expect(qVec, isNotNull);
      final hits = index.search(qVec!, limit: 3);
      expect(hits.first.poemKey, 'en:love');
      expect(hits.first.score, closeTo(1.0, 0.02));
    },
  );

  test(
    'Dart BertEmbedder reads Python MNB1 output via decodeEmbedderBytes',
    () async {
      final tempDir = Directory.systemTemp.createTempSync('mneme-py-mnb1-');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final modelPath = '${tempDir.path}/bert.bin.gz';
      final script =
          '''
import gzip, sys
sys.path.insert(0, 'tool')
import build_vectors as bv

h, ffn, out_dims, max_pos = 8, 12, 32, 8
vocab = ['[PAD]', '[UNK]', '[CLS]', '[SEP]', 'hi']
v = len(vocab)
def lin(o, i):
    return {
        'scales': [0.01] * o,
        'weights': [((r + c) % 5 - 2) for r in range(o) for c in range(i)],
        'bias': [0.0] * o,
    }
layer = {
    'q': lin(h, h), 'k': lin(h, h), 'v': lin(h, h), 'o': lin(h, h),
    'attn_ln_w': [1.0] * h, 'attn_ln_b': [0.0] * h,
    'ffn_up': lin(ffn, h), 'ffn_down': lin(h, ffn),
    'ffn_ln_w': [1.0] * h, 'ffn_ln_b': [0.0] * h,
}
mnb1 = bv.encode_mnb1(
    vocab,
    hidden_size=h,
    output_dims=out_dims,
    intermediate_size=ffn,
    num_heads=2,
    max_positions=max_pos,
    cls_token_id=2,
    sep_token_id=3,
    unk_token_id=1,
    word_scales=[0.05] * v,
    word_weights_i8=[((r + c) % 7 - 3) for r in range(v) for c in range(h)],
    pos_embeddings=[0.01] * (max_pos * h),
    emb_ln_weight=[1.0] * h,
    emb_ln_bias=[0.0] * h,
    layers=[layer],
    query_prefix='search_query: ',
    lowercase=True,
)
with gzip.open(r'$modelPath', 'wb') as f:
    f.write(mnb1)
''';
      final result = await Process.run('python3', ['-c', script]);
      expect(result.exitCode, 0, reason: '${result.stderr}');

      final modelBytes = Uint8List.fromList(
        GZipCodec().decode(File(modelPath).readAsBytesSync()),
      );
      final embedder = decodeEmbedderBytes(modelBytes);
      expect(embedder, isA<BertEmbedder>());
      expect(embedder.dims, 32);
      final vec = embedder.embed('hi');
      expect(vec, isNotNull);
      expect(vec!.length, 32);
    },
  );
}
