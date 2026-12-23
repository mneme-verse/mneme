import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/search/static_embedder.dart';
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
}
