import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/resources/resource_locks.dart';

void main() {
  test('dart locks mirror docs/model-lock.json', () {
    final lock = json.decode(
      File('docs/model-lock.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final models = (lock['models'] as List).cast<Map<String, dynamic>>();

    final lockedById = {
      for (final model in models) model['id'] as String: model,
    };

    expect(
      lockedSpeechModels.length,
      models.length,
      reason: 'every locked model appears in Dart constants',
    );
    for (final dart in lockedSpeechModels) {
      final json = lockedById[dart.id];
      expect(json, isNotNull, reason: '${dart.id} missing from lock file');
      expect(dart.url, json!['url']);
      expect(dart.sha256, json['sha256']);
      expect(dart.sizeBytes, json['size_bytes']);
    }

    final defaultJson = lockedById[defaultSpeechModelId];
    expect(defaultJson, isNotNull);
    expect(defaultJson!['role'], 'streaming-baseline');

    final russianJson = lockedById[russianSpeechModelId];
    expect(russianJson, isNotNull);
    expect(russianJson!['role'], 'russian-default');
    expect(russianJson['streaming'], isTrue);

    expect(
      speechModelLicenseFiles.keys.toSet(),
      lockedById.keys.toSet(),
      reason: 'every locked model carries a license notice',
    );
    for (final license in speechModelLicenseFiles.values) {
      final textFile = 'docs/licenses/$license.txt';
      expect(
        File(textFile).existsSync(),
        isTrue,
        reason: '$textFile must ship with the repo',
      );
    }
  });

  test(
    'selects GigaAM-v4 for Russian and English and default model otherwise',
    () {
      expect(speechModelIdForLanguage('ru'), russianSpeechModelId);
      expect(speechModelForLanguage('ru').id, 'gigaam-v4-e2e-rnnt-q8_0');
      expect(speechModelIdForLanguage('en'), russianSpeechModelId);
      expect(speechModelForLanguage('en').id, 'gigaam-v4-e2e-rnnt-q8_0');
      expect(speechModelIdForLanguage('fr'), defaultSpeechModelId);
      expect(
        speechModelForLanguage('fr').id,
        'nemotron-3.5-asr-streaming-0.6b-q8_0',
      );
    },
  );

  test('lock file references license texts that exist', () {
    final lock = json.decode(
      File('docs/model-lock.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final models = (lock['models'] as List).cast<Map<String, dynamic>>();
    for (final model in models) {
      final license = model['license'] as Map<String, dynamic>;
      expect(File(license['text_file'] as String).existsSync(), isTrue);
    }
  });

  test('lists bilingual GigaAM v4 and Nemotron for supported languages', () {
    expect(requiredVadModelFor(russianSpeechModelId), isNull);
    expect(requiredVadModelFor(defaultSpeechModelId), isNull);

    expect(
      availableSpeechModelsForLanguage('ru').map((m) => m.id),
      [russianSpeechModelId, defaultSpeechModelId],
    );
    expect(
      availableSpeechModelsForLanguage('en').map((m) => m.id),
      [russianSpeechModelId, defaultSpeechModelId],
    );
    expect(
      availableSpeechModelsForLanguage('uk').map((m) => m.id),
      [defaultSpeechModelId],
    );
    expect(
      availableSpeechModelsForLanguage('fr').map((m) => m.id),
      [defaultSpeechModelId],
    );
  });
}
