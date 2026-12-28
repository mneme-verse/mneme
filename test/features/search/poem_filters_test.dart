import 'package:flutter_test/flutter_test.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/features/search/models/poem_filters.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/poetry_repository.dart';

Poem _poem({
  required int id,
  required String key,
  required String title,
  String author = 'Author',
  String? year,
  String lang = 'ru',
  int? popularity,
}) {
  return Poem(
    id: id,
    title: title,
    authorNames: author,
    body: 'Line one\nLine two',
    year: year,
    poemKey: key,
    language: lang,
    contentHash: 'a' * 64,
    bodyDownloaded: true,
    popularity: popularity,
  );
}

StudyChunkItem _chunk({
  required int id,
  required String poemKey,
  String title = 'Poem',
  String author = 'Pushkin',
  int wrongWords = 0,
}) {
  return StudyChunkItem(
    chunkId: id,
    poemId: 1,
    poemKey: poemKey,
    poemTitle: title,
    authorNames: author,
    language: 'ru',
    poemBody: 'Line one\nLine two',
    chunkIndex: id,
    startToken: 0,
    endToken: 2,
    startLine: 0,
    endLine: 1,
    excerpt: 'Excerpt $id',
    status: wrongWords > 0
        ? StudyChunkStatus.mistake
        : StudyChunkStatus.mastered,
    wrongWordsCount: wrongWords,
    totalWordsCount: 2,
    lastScore: wrongWords > 0 ? 0.5 : 1,
    mistakes: const [],
  );
}

void main() {
  group('PoemFilterState', () {
    test('copyWith, equality, hashCode, restrictsLibrary, isModifiedFrom', () {
      const defaults = PoemFilterState();
      expect(defaults.status, PoemStatusFilter.all);
      expect(defaults.status.isChunkQueue, isFalse);
      expect(PoemStatusFilter.due.isChunkQueue, isTrue);
      expect(PoemStatusFilter.mistakes.isChunkQueue, isTrue);
      expect(PoemStatusFilter.unlearned.isChunkQueue, isTrue);
      expect(PoemStatusFilter.inStudy.isChunkQueue, isFalse);
      expect(PoemStatusFilter.notStarted.isChunkQueue, isFalse);
      expect(defaults.restrictsLibrary, isFalse);
      expect(
        const PoemFilterState(
          status: PoemStatusFilter.due,
        ).restrictsLibrary,
        isTrue,
      );
      expect(
        const PoemFilterState(
          status: PoemStatusFilter.notStarted,
        ).restrictsLibrary,
        isTrue,
      );
      expect(defaults.isModifiedFrom(defaults), isFalse);

      final due = defaults.copyWith(status: PoemStatusFilter.due);
      expect(due.restrictsLibrary, isTrue);
      expect(due.isModifiedFrom(defaults), isTrue);

      final all = due.copyWith(status: PoemStatusFilter.all);
      expect(all.restrictsLibrary, isFalse);
      expect(all.isModifiedFrom(defaults), isFalse);

      final withFilters = all.copyWith(
        author: 'Pushkin',
        source: PoemSourceFilter.my,
        language: 'ru',
        sort: PoemSortOrder.yearAsc,
      );
      expect(withFilters.restrictsLibrary, isTrue);
      expect(withFilters.author, 'Pushkin');
      expect(withFilters.language, 'ru');
      expect(
        withFilters,
        equals(
          const PoemFilterState(
            author: 'Pushkin',
            source: PoemSourceFilter.my,
            language: 'ru',
            sort: PoemSortOrder.yearAsc,
          ),
        ),
      );
      expect(
        withFilters.hashCode,
        equals(
          const PoemFilterState(
            author: 'Pushkin',
            source: PoemSourceFilter.my,
            language: 'ru',
            sort: PoemSortOrder.yearAsc,
          ).hashCode,
        ),
      );

      final cleared = withFilters.copyWith(
        clearAuthor: true,
        clearLanguage: true,
      );
      expect(cleared.author, isNull);
      expect(cleared.language, isNull);
    });
  });

  group('groupStudyItemsByPoem', () {
    test('groups chunks preserving order and applies <= 3 collapse rule', () {
      final groups = groupStudyItemsByPoem(
        chunks: [
          _chunk(id: 1, poemKey: 'ru:onegin', title: 'Onegin', wrongWords: 1),
          _chunk(id: 2, poemKey: 'ru:short', title: 'Short'),
          _chunk(id: 3, poemKey: 'ru:onegin', title: 'Onegin', wrongWords: 2),
          _chunk(id: 4, poemKey: 'ru:onegin', title: 'Onegin'),
          _chunk(id: 5, poemKey: 'ru:onegin', title: 'Onegin'),
        ],
        wholePoemDue: const [
          (
            poemId: 9,
            title: 'Winter',
            authorNames: 'Pushkin',
            poemKey: 'user:abc',
            language: 'ru',
          ),
        ],
      );

      expect(groups.map((g) => g.poemKey), [
        'ru:onegin',
        'ru:short',
        'user:abc',
      ]);
      expect(groups[0].chunks, hasLength(4));
      expect(groups[0].itemCount, 4);
      expect(groups[0].defaultExpanded, isFalse);
      expect(groups[0].totalWrongWords, 3);
      expect(groups[0].isCustom, isFalse);

      expect(groups[1].chunks, hasLength(1));
      expect(groups[1].defaultExpanded, isTrue);

      expect(groups[2].chunks, isEmpty);
      expect(groups[2].itemCount, 1);
      expect(groups[2].isCustom, isTrue);
      expect(groups[2].wholePoemDue?.title, 'Winter');
    });
  });

  group('sortPoems', () {
    test('sorts by default, titleAsc (ё/е), yearAsc, and studyProgress', () {
      final p1 = _poem(id: 1, key: 'k1', title: 'Зимнее утро', year: '1829');
      final p2 = _poem(id: 2, key: 'k2', title: 'Берёза', year: '1820');
      final p3 = _poem(id: 3, key: 'k3', title: 'Ай');
      final p4 = _poem(id: 4, key: 'k4', title: 'Бал', year: 'bad');
      final p5 = _poem(id: 5, key: 'k5', title: 'Век', year: '1820');
      final list = [p1, p2, p3, p4, p5];

      expect(
        sortPoems(list, PoemSortOrder.defaultOrder).map((p) => p.poemKey),
        ['k1', 'k2', 'k3', 'k4', 'k5'],
      );
      expect(
        sortPoems([p1], PoemSortOrder.titleAsc).map((p) => p.poemKey),
        ['k1'],
      );
      expect(
        sortPoems(list, PoemSortOrder.titleAsc).map((p) => p.poemKey),
        ['k3', 'k4', 'k2', 'k5', 'k1'],
      );
      expect(
        sortPoems(list, PoemSortOrder.yearAsc).map((p) => p.poemKey),
        ['k2', 'k5', 'k1', 'k3', 'k4'],
      );
      expect(
        sortPoems(
          list,
          PoemSortOrder.studyProgress,
          progressByKey: const {'k1': 0.5, 'k2': 1.0, 'k3': 0.5},
        ).map((p) => p.poemKey),
        ['k2', 'k3', 'k1', 'k4', 'k5'],
      );
    });

    test('defaultBrowse puts user poems first and sorts naturally', () {
      final alpha = _poem(id: 1, key: 'en:alpha', title: 'Alpha 10');
      final alpha2 = _poem(id: 2, key: 'en:alpha2', title: 'Alpha 2');
      final user10 = _poem(id: 3, key: 'user:10', title: 'Zebra 10');
      final user2 = _poem(id: 4, key: 'user:2', title: 'Zebra 2');
      final popular = _poem(
        id: 5,
        key: 'en:pop',
        title: 'Zeta Poem',
        popularity: 500,
      );
      final poems = [alpha, user10, popular, alpha2, user2];

      expect(
        sortPoems(
          poems,
          PoemSortOrder.defaultOrder,
          defaultBrowse: true,
        ).map((p) => p.poemKey),
        ['user:2', 'user:10', 'en:pop', 'en:alpha2', 'en:alpha'],
      );

      final entries = [
        for (final p in poems)
          (
            poemKey: p.poemKey,
            title: p.title,
            year: p.year,
            language: p.language,
            popularity: p.popularity ?? 0,
            lineCount: p.lineCount,
          ),
      ];
      expect(
        sortPoemEntries(
          entries,
          PoemSortOrder.defaultOrder,
          defaultBrowse: true,
        ).map((e) => e.poemKey),
        ['user:2', 'user:10', 'en:pop', 'en:alpha2', 'en:alpha'],
      );
    });

    test('sorts embedded numbers naturally without overflow', () {
      final titles = [
        'Сонет 100',
        'Сонет 2',
        'Сонет 10',
        'Сонет 1',
        'Глава 1.10',
        'Глава 1.2',
        '19 октября',
        '2 ноября',
      ];
      final sorted = [...titles]..sort(compareNatural);
      expect(sorted, [
        '2 ноября',
        '19 октября',
        'Глава 1.2',
        'Глава 1.10',
        'Сонет 1',
        'Сонет 2',
        'Сонет 10',
        'Сонет 100',
      ]);

      expect(compareNatural('02', '2'), lessThan(0));
      expect(compareNatural('2', '02'), greaterThan(0));
      expect(compareNatural('000', '0'), greaterThan(0));
      expect(compareNatural('Сонет 02', 'Сонет 2'), lessThan(0));
      expect(compareNatural('Сонет 2', 'Сонет 2а'), lessThan(0));
      expect(
        compareNatural('100000000000000000000', '99999999999999999999'),
        greaterThan(0),
      );
      expect(
        compareNatural('100000000000000000001', '100000000000000000002'),
        lessThan(0),
      );
    });

    test('ignores edge punctuation, folds ё/е, and breaks ties stably', () {
      final titles = [
        '«Я помню чудное мгновенье»',
        '*** («Арион»)',
        '***',
        'Берёза',
        'Анчар',
        '«Анчар»',
      ];
      final sorted = [...titles]..sort(compareNatural);
      expect(sorted, [
        '***',
        '«Анчар»',
        'Анчар',
        '*** («Арион»)',
        'Берёза',
        '«Я помню чудное мгновенье»',
      ]);

      // Normalized tie-breaker and raw tie-breaker.
      expect(compareNatural('Береза', 'Берёза'), lessThan(0));
      expect(compareNatural('а', 'А'), greaterThan(0));
      expect(compareNatural('Сонет 2', 'Сонет 2'), 0);
    });
  });

  group('isStrongAuthorQuery', () {
    const authors = [
      AuthorListItem(
        author: Author(id: 1, name: 'Александр Пушкин', poemCount: 10),
        language: 'ru',
      ),
      AuthorListItem(
        author: Author(id: 2, name: '   ', poemCount: 1),
        language: 'ru',
      ),
    ];

    test('detects prefix and full author queries only', () {
      expect(isStrongAuthorQuery('', authors), isFalse);
      expect(isStrongAuthorQuery('Пушкин', authors), isTrue);
      expect(isStrongAuthorQuery('александр пуш', authors), isTrue);
      expect(isStrongAuthorQuery('Пушкин зима', authors), isFalse);
      expect(isStrongAuthorQuery('Пушкин', const []), isFalse);
    });
  });

  group('splitAuthorNames', () {
    test('splits, trims, and ignores blanks', () {
      expect(splitAuthorNames(' Pushkin , , Lermontov '), [
        'Pushkin',
        'Lermontov',
      ]);
      expect(splitAuthorNames('  '), isEmpty);
    });
  });
}
