import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/recitation/engine/transcribe_progress.dart';

void main() {
  group('TranscribePrepareProgress', () {
    test(
      'computes clamped fraction only while downloading with known total',
      () {
        const downloading = TranscribePrepareProgress(
          stage: TranscribePrepareStage.downloading,
          receivedBytes: 5 * 1024 * 1024,
          totalBytes: 20 * 1024 * 1024,
        );
        expect(downloading.fraction, 0.25);

        const overflow = TranscribePrepareProgress(
          stage: TranscribePrepareStage.downloading,
          receivedBytes: 25,
          totalBytes: 20,
        );
        expect(overflow.fraction, 1.0);

        const unknownTotal = TranscribePrepareProgress(
          stage: TranscribePrepareStage.downloading,
          receivedBytes: 100,
        );
        expect(unknownTotal.fraction, isNull);

        const loading = TranscribePrepareProgress(
          stage: TranscribePrepareStage.loading,
          receivedBytes: 10,
          totalBytes: 10,
        );
        expect(loading.fraction, isNull);
      },
    );
  });
}
