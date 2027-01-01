import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/app/web_session_state.dart';

void main() {
  group('HomeSessionState', () {
    test('round-trips JSON and supports copyWith, ==, and hashCode', () {
      const initial = HomeSessionState(
        searchQuery: 'raven',
        studyOnly: true,
        customOnly: true,
        authorFilter: 'Edgar Poe',
        languageFilter: 'en',
        studyTab: 'mistakes',
        selectedSearchPoemKey: 'en:raven',
        selectedSearchChunkId: 12,
        selectedStudyChunkId: 34,
        selectedStudyPoemKey: 'en:annabel',
        embeddedChunkDisplayMode: 'revealed',
        embeddedChunkBeforeContext: 1,
        embeddedChunkAfterContext: 2,
      );

      final roundTripped = HomeSessionState.fromJson(initial.toJson());
      expect(roundTripped, equals(initial));
      expect(roundTripped.hashCode, equals(initial.hashCode));

      final cleared = initial.copyWith(
        authorFilter: null,
        languageFilter: null,
        selectedSearchPoemKey: null,
        selectedSearchChunkId: null,
        selectedStudyChunkId: null,
        selectedStudyPoemKey: null,
        embeddedChunkDisplayMode: null,
      );
      expect(cleared.authorFilter, isNull);
      expect(cleared.languageFilter, isNull);
      expect(cleared.selectedSearchPoemKey, isNull);
      expect(cleared.selectedSearchChunkId, isNull);
      expect(cleared.selectedStudyChunkId, isNull);
      expect(cleared.selectedStudyPoemKey, isNull);
      expect(cleared.embeddedChunkDisplayMode, isNull);

      final unchanged = initial.copyWith(searchQuery: 'bells');
      expect(unchanged.searchQuery, 'bells');
      expect(unchanged.authorFilter, 'Edgar Poe');
      expect(unchanged.studyOnly, isTrue);
      expect(unchanged, isNot(equals(initial)));
    });

    test('defensively coerces invalid fields and studyTab values', () {
      final parsed = HomeSessionState.fromJson(const <String, Object?>{
        'searchQuery': 123,
        'studyOnly': 'yes',
        'customOnly': 1,
        'authorFilter': '',
        'languageFilter': 42,
        'studyTab': 'unknown',
        'selectedSearchChunkId': 5.0,
        'selectedStudyChunkId': 3.7,
        'embeddedChunkBeforeContext': -1,
        'embeddedChunkAfterContext': 2.0,
      });

      expect(parsed.searchQuery, '');
      expect(parsed.studyOnly, isFalse);
      expect(parsed.customOnly, isFalse);
      expect(parsed.authorFilter, isNull);
      expect(parsed.languageFilter, isNull);
      expect(parsed.studyTab, 'due');
      expect(parsed.selectedSearchChunkId, 5);
      expect(parsed.selectedStudyChunkId, isNull);
      expect(parsed.embeddedChunkBeforeContext, 0);
      expect(parsed.embeddedChunkAfterContext, 2);

      expect(
        HomeSessionState.fromJson(const {'studyTab': 'unlearned'}).studyTab,
        'unlearned',
      );
    });
  });

  group('SavedRouteState', () {
    test('round-trips all route subtypes with equality and hashCode', () {
      const settings = SavedSettingsRoute();
      const reader = SavedReaderRoute(
        poemId: 7,
        poemKey: 'en:7',
        language: 'en',
        reviewMode: true,
      );
      const chunkReview = SavedChunkReviewRoute(
        chunkIds: [1, 2, 3],
        index: 1,
        displayMode: 'hidden',
        beforeContext: 1,
        afterContext: 2,
      );
      const recitation = SavedRecitationRoute(
        language: 'ru',
        targetPoemId: 9,
        targetPoemKey: 'ru:9',
        targetLanguage: 'ru',
        startToken: 0,
        endToken: 16,
      );
      const importRoute = SavedImportPoemRoute(
        editingPoemKey: 'user:1',
        editingPoemId: 100,
        editingPoemLanguage: 'en',
        title: 'Title',
        author: 'Author',
        year: '1845',
        body: 'Line one\nLine two',
        editorMode: 'blocks',
        language: 'en',
        languageManuallySet: true,
        addToStudy: false,
        sourceUrl: 'https://example.com/poem',
      );

      for (final route in <SavedRouteState>[
        settings,
        reader,
        chunkReview,
        recitation,
        importRoute,
      ]) {
        final decoded = SavedRouteState.tryFromJson(route.toJson());
        expect(decoded, equals(route));
        expect(decoded.hashCode, equals(route.hashCode));
      }
    });

    test('returns null for malformed or unknown routes', () {
      expect(SavedRouteState.tryFromJson('not-a-map'), isNull);
      expect(SavedRouteState.tryFromJson(const {'type': 'unknown'}), isNull);
      expect(SavedRouteState.tryFromJson(const {'type': 'reader'}), isNull);
      expect(
        SavedRouteState.tryFromJson(const {'type': 'chunk_review'}),
        isNull,
      );
      expect(
        SavedRouteState.tryFromJson(const {
          'type': 'chunk_review',
          'chunkIds': ['bad'],
        }),
        isNull,
      );
      expect(
        SavedRouteState.tryFromJson(const {
          123: 'ignored',
          'type': 'settings',
        }),
        equals(const SavedSettingsRoute()),
      );
    });

    test('defensively decodes recitation and import defaults', () {
      final recitation = SavedRecitationRoute.fromJson(const {
        'type': 'recitation',
        'startToken': -4,
        'endToken': 10.0,
      });
      expect(recitation.startToken, isNull);
      expect(recitation.endToken, 10);

      final importRoute = SavedImportPoemRoute.fromJson(const {
        'type': 'import',
        'editorMode': 'invalid',
        'language': 'fr',
      });
      expect(importRoute.editorMode, 'text');
      expect(importRoute.language, 'fr');
      expect(importRoute.addToStudy, isTrue);

      final blankLangRoute = SavedImportPoemRoute.fromJson(const {
        'type': 'import',
        'language': '   ',
      });
      expect(blankLangRoute.language, 'ru');
    });
  });

  group('WebSessionState', () {
    test('encodes and decodes complete snapshot', () {
      const state = WebSessionState(
        home: HomeSessionState(searchQuery: 'autumn', studyTab: 'unlearned'),
        routes: [
          SavedReaderRoute(poemId: 1, poemKey: 'en:1', language: 'en'),
          SavedImportPoemRoute(title: 'Draft', body: 'Lines'),
        ],
      );

      final encoded = state.encode();
      final decoded = WebSessionState.tryDecode(encoded);
      expect(decoded, equals(state));
      expect(decoded.hashCode, equals(state.hashCode));
    });

    test('rejects invalid JSON, non-maps, and schema mismatches', () {
      expect(WebSessionState.tryDecode(null), isNull);
      expect(WebSessionState.tryDecode(''), isNull);
      expect(WebSessionState.tryDecode('{invalid'), isNull);
      expect(WebSessionState.tryDecode('[]'), isNull);
      expect(
        WebSessionState.tryDecode(jsonEncode({'schemaVersion': 999})),
        isNull,
      );

      // Missing/invalid home and malformed route entry still decode safely.
      final partial = WebSessionState.tryDecode(
        jsonEncode({
          'schemaVersion': webSessionSchemaVersion,
          'home': 'bad',
          'routes': [
            {'type': 'settings'},
            {'type': 'nope'},
          ],
        }),
      );
      expect(partial, isNotNull);
      expect(partial!.home, const HomeSessionState());
      expect(partial.routes, const [SavedSettingsRoute()]);
    });
  });
}
