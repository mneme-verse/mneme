import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'dart_bridge extract-rescore-spans and score-rescore round trip',
    () async {
      final dir = Directory.systemTemp.createTempSync('dart-bridge-rescore-');
      addTearDown(() => dir.deleteSync(recursive: true));

      final manifest = File('${dir.path}/manifest.jsonl')
        ..writeAsStringSync(
          '${jsonEncode({
            'clip_id': 'c1',
            'split': 'val',
            'language': 'ru',
            'layer': 'tts',
            'error_type': 'clean',
            'reference_text': 'мороз и солнце день чудесный',
            'rare_words': ['чудесный'],
          })}\n'
          '${jsonEncode({
            'clip_id': 'c2',
            'split': 'test',
            'language': 'ru',
            'layer': 'human',
            'error_type': 'clean',
            'reference_text': 'белеет парус одинокий',
            'perturbations': [
              {
                'error_type': 'substitution_phonetic',
                'text': 'белеет паруса одинокий',
                'original_words': ['парус'],
                'replacement_words': ['паруса'],
              },
            ],
          })}\n',
        );

      final results = File('${dir.path}/eval.jsonl')
        ..writeAsStringSync(
          '${jsonEncode({
            'config_id': 'cfg',
            'job_id': 'c1::clean',
            'mode': 'stream',
            'transcript': 'мороз и солнце день чудесной',
            'token_texts': [' мороз', ' и', ' солнце', ' день', ' чудесной'],
            'token_frames': [2, 5, 8, 12, 16],
          })}\n'
          '${jsonEncode({
            'config_id': 'cfg',
            'job_id': 'c2::pert_0_substitution_phonetic',
            'mode': 'stream',
            'transcript': 'белеет парус одинокий',
            'token_texts': [' белеет', ' парус', ' одинокий'],
            'token_frames': [2, 6, 12],
          })}\n',
        );

      final spansFile = File('${dir.path}/spans.jsonl');
      final extract = await Process.run('dart', [
        'run',
        'tool/boosting/dart_bridge.dart',
        'extract-rescore-spans',
        '--manifest',
        manifest.path,
        '--results',
        results.path,
        '--out',
        spansFile.path,
      ]);
      expect(extract.exitCode, 0, reason: '${extract.stderr}');
      final spans = spansFile
          .readAsLinesSync()
          .where((l) => l.trim().isNotEmpty)
          .map((l) => jsonDecode(l) as Map<String, Object?>)
          .toList();
      expect(spans, hasLength(2));
      expect(spans[0]['label'], 'clean_rare');
      expect(spans[1]['label'], 'sub_phon');

      final rescoreFile = File('${dir.path}/rescore.jsonl')
        ..writeAsStringSync(
          '${jsonEncode({
            'span_id': spans[0]['span_id'],
            'ilm_weight': 0.2,
            'ok': true,
            'delta_score': 1.2,
            'expected_min_token_logp': -0.7,
            'rescore_ms': 3.5,
          })}\n'
          '${jsonEncode({
            'span_id': spans[1]['span_id'],
            'ilm_weight': 0.2,
            'ok': true,
            'delta_score': -1.5,
            'expected_min_token_logp': -3.2,
            'rescore_ms': 3.0,
          })}\n',
        );

      final reportFile = File('${dir.path}/report.json');
      final score = await Process.run('dart', [
        'run',
        'tool/boosting/dart_bridge.dart',
        'score-rescore',
        '--spans',
        spansFile.path,
        '--rescore',
        rescoreFile.path,
        '--out',
        reportFile.path,
      ]);
      expect(score.exitCode, 0, reason: '${score.stderr}');
      final report =
          jsonDecode(reportFile.readAsStringSync()) as Map<String, Object?>;
      expect(report.containsKey('0.20'), isTrue);
    },
  );
}
