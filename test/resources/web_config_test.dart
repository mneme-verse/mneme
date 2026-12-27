import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/web_config.dart';

void main() {
  group('web_config', () {
    test('normalizeBaseUrl trims and ensures trailing slash', () {
      expect(normalizeBaseUrl(''), isNull);
      expect(normalizeBaseUrl('   '), isNull);
      expect(
        normalizeBaseUrl('https://assets.example.com/data'),
        Uri.parse('https://assets.example.com/data/'),
      );
      expect(
        normalizeBaseUrl('https://assets.example.com/data/'),
        Uri.parse('https://assets.example.com/data/'),
      );
    });

    test(
      'resolveCorpusManifestUrl handles configured, web demo, and native',
      () {
        expect(
          resolveCorpusManifestUrl(
            isWeb: true,
            configuredBaseUrl: 'https://r2.example.com',
          ),
          Uri.parse('https://r2.example.com/$corpusReleaseTag/manifest.json'),
        );
        expect(
          resolveCorpusManifestUrl(
            isWeb: true,
            configuredBaseUrl: 'https://r2.example.com/data-v1.0+2',
          ),
          Uri.parse('https://r2.example.com/$corpusReleaseTag/manifest.json'),
        );
        expect(
          resolveCorpusManifestUrl(
            isWeb: true,
            configuredBaseUrl: 'https://r2.example.com/bucket/data-v1.0+2/',
          ),
          Uri.parse(
            'https://r2.example.com/bucket/$corpusReleaseTag/manifest.json',
          ),
        );
        expect(
          resolveCorpusManifestUrl(
            isWeb: true,
            configuredBaseUrl: 'https://r2.example.com/e2e-corpus',
          ),
          Uri.parse('https://r2.example.com/e2e-corpus/manifest.json'),
        );
        expect(
          resolveCorpusManifestUrl(isWeb: true),
          isNull,
        );
        expect(
          resolveCorpusManifestUrl(isWeb: false),
          corpusReleaseBase(corpusReleaseTag).resolve('manifest.json'),
        );
      },
    );

    test(
      'resolveCorpusLatestUrl resolves bucket root and versioned paths only',
      () {
        expect(
          resolveCorpusLatestUrl(configuredBaseUrl: 'https://r2.example.com'),
          Uri.parse('https://r2.example.com/latest.json'),
        );
        expect(
          resolveCorpusLatestUrl(
            configuredBaseUrl: 'https://r2.example.com/data-v1.0+2',
          ),
          Uri.parse('https://r2.example.com/latest.json'),
        );
        expect(
          resolveCorpusLatestUrl(
            configuredBaseUrl: 'https://r2.example.com/bucket/data-v1.0+2/',
          ),
          Uri.parse('https://r2.example.com/bucket/latest.json'),
        );
        expect(
          resolveCorpusLatestUrl(
            configuredBaseUrl: 'https://r2.example.com/e2e-corpus',
          ),
          isNull,
        );
        expect(resolveCorpusLatestUrl(), isNull);
      },
    );

    test('resolveSherpaModelsBaseUrl prefers explicit then corpus base', () {
      expect(
        resolveSherpaModelsBaseUrl(
          modelsBaseUrl: 'https://models.example.com/asr',
          corpusBaseUrl: 'https://r2.example.com/data',
        ),
        Uri.parse('https://models.example.com/asr/'),
      );
      expect(
        resolveSherpaModelsBaseUrl(
          corpusBaseUrl: 'https://r2.example.com/data',
        ),
        Uri.parse('https://r2.example.com/data/sherpa-models/'),
      );
      expect(
        resolveSherpaModelsBaseUrl(),
        isNull,
      );
    });

    test('resolveSherpaWasmBaseUrl defaults to sherpa/', () {
      expect(resolveSherpaWasmBaseUrl(wasmBaseUrl: ''), Uri.parse('sherpa/'));
      expect(
        resolveSherpaWasmBaseUrl(wasmBaseUrl: '/cdn/sherpa'),
        Uri.parse('/cdn/sherpa/'),
      );
    });

    test(
      'webSherpaModelFor uses bilingual GigaAM v4 for ru, en, and fallback',
      () {
        final ru = webSherpaModelFor('ru');
        expect(ru.language, 'ru');
        expect(
          ru.id,
          'sherpa-onnx-nemo-transducer-punct-giga-am-v4-ru-en-2026-11-28',
        );
        expect(ru.mode, 'offline');
        expect(ru.modelType, 'nemo_transducer');
        expect(ru.featureDim, 64);
        expect(ru.files, [ru.encoder, ru.decoder, ru.joiner, ru.tokens]);

        final en = webSherpaModelFor('en');
        expect(en.language, 'en');
        expect(en.id, ru.id);
        expect(en.mode, 'offline');
        expect(en.modelType, 'nemo_transducer');
        expect(en.featureDim, 64);

        final fallback = webSherpaModelFor('fr');
        expect(fallback.language, 'en');
        expect(fallback.id, ru.id);
        expect(fallback.mode, 'offline');
        expect(fallback.modelType, 'nemo_transducer');
        expect(fallback.featureDim, 64);
      },
    );

    test('resolveRecitationModelPath switches between web and native', () {
      expect(
        resolveRecitationModelPath(
          isWeb: true,
          language: 'ru',
          nativeModelPath: () => fail('must not resolve native path on web'),
        ),
        'sherpa-onnx:ru',
      );
      expect(
        resolveRecitationModelPath(
          isWeb: true,
          nativeModelPath: () => fail('must not resolve native path on web'),
        ),
        'sherpa-onnx:en',
      );
      expect(
        resolveRecitationModelPath(
          isWeb: false,
          language: 'ru',
          nativeModelPath: () => '/tmp/model.gguf',
        ),
        '/tmp/model.gguf',
      );
    });
  });
}
