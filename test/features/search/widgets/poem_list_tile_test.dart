import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/features/search/models/poem_filters.dart';
import 'package:mneme/features/search/widgets/poem_list_tile.dart';
import 'package:mneme/features/search/widgets/study_poem_group_tile.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/recitation/poem_chunker.dart';

ThemeData _testTheme() => ThemeData(
  useMaterial3: true,
  colorScheme: MnemeTheme.colorSchemeFor(
    Brightness.light,
    MnemeThemeStyle.classic,
  ),
);

Widget _wrap(Widget child, {ThemeData? theme}) {
  return MaterialApp(
    theme: theme ?? _testTheme(),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: child),
  );
}

Poem _poem({
  int id = 1,
  String poemKey = 'en:sample',
  String title = 'Winter Morning',
  String authorNames = 'Alexander Pushkin',
  String body = 'Line 1\nLine 2',
  String? year = '1829',
  String language = 'en',
  bool bodyDownloaded = true,
  int? lineCount,
}) {
  return Poem(
    id: id,
    title: title,
    authorNames: authorNames,
    body: body,
    year: year,
    poemKey: poemKey,
    language: language,
    contentHash: 'abc',
    bodyDownloaded: bodyDownloaded,
    lineCount: lineCount,
  );
}

void main() {
  group('PoemListTile leading icon', () {
    testWidgets(
      'undownloaded regular poem shows muted cloud icon with tooltip in '
      'leading slot only',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          final theme = _testTheme();
          final scheme = theme.colorScheme;
          final poem = _poem(body: '', bodyDownloaded: false, lineCount: 40);

          await tester.pumpWidget(
            _wrap(
              PoemListTile(poem: poem, onTap: () {}),
              theme: theme,
            ),
          );

          final cloudFinder = find.byIcon(Icons.cloud_download_outlined);
          expect(cloudFinder, findsOneWidget);
          expect(find.byIcon(Icons.menu_book_outlined), findsNothing);

          final icon = tester.widget<Icon>(cloudFinder);
          expect(icon.size, 20);
          expect(icon.color, scheme.outline);

          expect(find.byTooltip('Not downloaded'), findsOneWidget);
          expect(
            find.ancestor(of: cloudFinder, matching: find.byType(Tooltip)),
            findsOneWidget,
          );
          expect(tester.getSemantics(cloudFinder).tooltip, 'Not downloaded');
          expect(
            find.ancestor(of: cloudFinder, matching: find.byType(Wrap)),
            findsNothing,
          );
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets(
      'downloaded regular poem shows book icon without tooltip or cloud icon',
      (tester) async {
        final theme = _testTheme();
        final scheme = theme.colorScheme;

        await tester.pumpWidget(
          _wrap(
            PoemListTile(poem: _poem(), onTap: () {}),
            theme: theme,
          ),
        );

        final bookFinder = find.byIcon(Icons.menu_book_outlined);
        expect(bookFinder, findsOneWidget);
        expect(find.byIcon(Icons.cloud_download_outlined), findsNothing);
        expect(find.byType(Tooltip), findsNothing);

        final icon = tester.widget<Icon>(bookFinder);
        expect(icon.size, 20);
        expect(icon.color, scheme.onSurfaceVariant);
      },
    );

    testWidgets(
      'inStudy shows school icon with tooltip and takes priority over '
      'undownloaded and custom',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          final theme = _testTheme();
          final scheme = theme.colorScheme;

          await tester.pumpWidget(
            _wrap(
              PoemListTile(
                poem: _poem(
                  poemKey: 'user:1',
                  body: '',
                  bodyDownloaded: false,
                ),
                inStudy: true,
                onTap: () {},
              ),
              theme: theme,
            ),
          );

          final studyIconFinder = find.byIcon(Icons.school_outlined);
          expect(studyIconFinder, findsOneWidget);
          expect(find.byIcon(Icons.edit_note), findsNothing);
          expect(find.byIcon(Icons.cloud_download_outlined), findsNothing);
          expect(find.byIcon(Icons.menu_book_outlined), findsNothing);
          expect(find.text('In study'), findsNothing);

          final icon = tester.widget<Icon>(studyIconFinder);
          expect(icon.size, 20);
          expect(icon.color, scheme.primary);

          expect(find.byTooltip('In study'), findsOneWidget);
          expect(tester.getSemantics(studyIconFinder).tooltip, 'In study');
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets(
      'custom poem shows edit_note icon with tooltip when not inStudy',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          final theme = _testTheme();
          final scheme = theme.colorScheme;

          await tester.pumpWidget(
            _wrap(
              PoemListTile(
                poem: _poem(poemKey: 'user:1', bodyDownloaded: false),
                onTap: () {},
              ),
              theme: theme,
            ),
          );

          final editIconFinder = find.byIcon(Icons.edit_note);
          expect(editIconFinder, findsOneWidget);
          expect(find.byIcon(Icons.cloud_download_outlined), findsNothing);
          expect(find.byIcon(Icons.menu_book_outlined), findsNothing);
          expect(find.text('My'), findsNothing);

          final icon = tester.widget<Icon>(editIconFinder);
          expect(icon.size, 20);
          expect(icon.color, scheme.secondary);

          expect(find.byTooltip('My'), findsOneWidget);
          expect(tester.getSemantics(editIconFinder).tooltip, 'My');
        } finally {
          semantics.dispose();
        }
      },
    );
  });

  group('Status badges omitted', () {
    testWidgets(
      'PoemListTile renders no text pills across plain, inStudy, custom, and '
      'combined states',
      (tester) async {
        for (final (poem, inStudy) in [
          (_poem(), false),
          (_poem(), true),
          (_poem(poemKey: 'user:42'), false),
          (_poem(poemKey: 'user:7'), true),
        ]) {
          await tester.pumpWidget(
            _wrap(PoemListTile(poem: poem, inStudy: inStudy, onTap: () {})),
          );

          expect(
            find.descendant(
              of: find.descendant(
                of: find.byType(PoemListTile),
                matching: find.byType(DecoratedBox),
              ),
              matching: find.byType(Text),
            ),
            findsNothing,
          );
          expect(find.text('In study'), findsNothing);
          expect(find.text('My'), findsNothing);
          expect(find.text('Edited'), findsNothing);
        }
      },
    );

    testWidgets(
      'StudyPoemGroupTile omits My and Edited badges while keeping count '
      'badge, author link, and language label',
      (tester) async {
        const chunk = StudyChunkItem(
          chunkId: 10,
          poemId: 1,
          poemKey: 'user:123',
          poemTitle: 'Beta Dusk',
          authorNames: 'Alice Poet',
          language: 'en',
          poemBody: 'Body',
          chunkIndex: 0,
          startToken: 0,
          endToken: 1,
          startLine: 0,
          endLine: 0,
          excerpt: 'Mistake line',
          status: StudyChunkStatus.mistake,
          wrongWordsCount: 1,
          totalWordsCount: 2,
          lastScore: 0.5,
          mistakes: [],
        );
        const customGroup = StudyPoemGroup(
          poemKey: 'user:123',
          poemId: 1,
          title: 'Beta Dusk',
          authorNames: 'Alice Poet',
          language: 'en',
          chunks: [chunk],
        );
        const editedGroup = StudyPoemGroup(
          poemKey: 'en:edited',
          poemId: 2,
          title: 'Edited Ode',
          authorNames: 'Bob Bard',
          language: 'ru',
          isEdited: true,
          chunks: [],
        );

        await tester.pumpWidget(
          _wrap(
            ListView(
              children: [
                StudyPoemGroupTile(
                  group: customGroup,
                  statusFilter: PoemStatusFilter.mistakes,
                  showLangBadge: true,
                  expanded: false,
                  onToggleExpanded: () {},
                  onChunkTap: (_, _) {},
                  onPoemTap: () {},
                  onPracticePoem: () {},
                  onRemovePoem: () {},
                ),
                StudyPoemGroupTile(
                  group: editedGroup,
                  statusFilter: PoemStatusFilter.all,
                  showLangBadge: true,
                  expanded: false,
                  onToggleExpanded: () {},
                  onChunkTap: (_, _) {},
                  onPoemTap: () {},
                  onPracticePoem: () {},
                  onRemovePoem: () {},
                ),
              ],
            ),
          ),
        );

        expect(find.text('My'), findsNothing);
        expect(find.text('Edited'), findsNothing);
        expect(find.text('1 · 1 mistake'), findsOneWidget);
        expect(find.text('Whole poem · Due'), findsOneWidget);
        expect(find.text('Alice Poet'), findsOneWidget);
        expect(find.text('Bob Bard'), findsOneWidget);
        expect(find.text('EN'), findsOneWidget);
        expect(find.text('RU'), findsOneWidget);
      },
    );
  });

  group('PoemListTile bottom metadata', () {
    testWidgets(
      'renders year, separator, line count, and language as plain text',
      (tester) async {
        final poem = _poem(
          year: '1857',
          body: '',
          bodyDownloaded: false,
          lineCount: 40,
        );
        await tester.pumpWidget(
          _wrap(PoemListTile(poem: poem, showLangBadge: true, onTap: () {})),
        );

        final lengthFinder = find.byKey(
          ValueKey('poem-length-badge-${poem.poemKey}'),
        );
        expect(find.text('1857'), findsOneWidget);
        expect(find.text(' · '), findsOneWidget);
        expect(lengthFinder, findsOneWidget);
        expect(find.text('40 l.'), findsOneWidget);
        expect(find.text('EN'), findsOneWidget);

        expect(
          find.descendant(
            of: find.descendant(
              of: find.byType(PoemListTile),
              matching: find.byType(DecoratedBox),
            ),
            matching: find.byType(Text),
          ),
          findsNothing,
        );
      },
    );

    testWidgets('year only omits separator', (tester) async {
      await tester.pumpWidget(
        _wrap(
          PoemListTile(
            poem: _poem(year: '1857', body: '', bodyDownloaded: false),
            onTap: () {},
          ),
        ),
      );

      expect(find.text('1857'), findsOneWidget);
      expect(find.text(' · '), findsNothing);
      expect(find.text('40 l.'), findsNothing);
    });

    testWidgets('line count only omits separator', (tester) async {
      final poem = _poem(
        year: null,
        body: '',
        bodyDownloaded: false,
        lineCount: 40,
      );
      await tester.pumpWidget(_wrap(PoemListTile(poem: poem, onTap: () {})));

      expect(find.text(' · '), findsNothing);
      expect(
        find.byKey(ValueKey('poem-length-badge-${poem.poemKey}')),
        findsOneWidget,
      );
      expect(find.text('40 l.'), findsOneWidget);
    });
  });
}
