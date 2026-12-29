import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/features/search/widgets/poem_list_tile.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';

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
      'undownloaded regular poem shows muted cloud icon with tooltip and '
      'semantic label in leading slot only',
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

    testWidgets('downloaded regular poem shows book icon and no cloud icon', (
      tester,
    ) async {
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

      final icon = tester.widget<Icon>(bookFinder);
      expect(icon.size, 20);
      expect(icon.color, scheme.onSurfaceVariant);
    });

    testWidgets('inStudy takes priority over undownloaded cloud icon', (
      tester,
    ) async {
      final theme = _testTheme();
      final scheme = theme.colorScheme;

      await tester.pumpWidget(
        _wrap(
          PoemListTile(
            poem: _poem(body: '', bodyDownloaded: false),
            inStudy: true,
            onTap: () {},
          ),
          theme: theme,
        ),
      );

      final studyIconFinder = find.byIcon(Icons.school_outlined);
      expect(studyIconFinder, findsOneWidget);
      expect(find.byIcon(Icons.cloud_download_outlined), findsNothing);
      expect(find.byIcon(Icons.menu_book_outlined), findsNothing);

      final icon = tester.widget<Icon>(studyIconFinder);
      expect(icon.size, 20);
      expect(icon.color, scheme.primary);
    });

    testWidgets('custom poem shows edit_note icon when not inStudy', (
      tester,
    ) async {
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

      final icon = tester.widget<Icon>(editIconFinder);
      expect(icon.size, 20);
      expect(icon.color, scheme.secondary);
    });
  });

  group('PoemListTile status badges', () {
    testWidgets('plain poem has no status badge in title row', (tester) async {
      await tester.pumpWidget(_wrap(PoemListTile(poem: _poem(), onTap: () {})));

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
    });

    testWidgets('edited badge appears in title row when not inStudy', (
      tester,
    ) async {
      final poem = _poem();
      await tester.pumpWidget(
        _wrap(PoemListTile(poem: poem, isEdited: true, onTap: () {})),
      );

      final badgeFinder = find.byKey(
        ValueKey('poem-edited-badge-${poem.poemKey}'),
      );
      expect(badgeFinder, findsOneWidget);
      expect(
        find.ancestor(of: badgeFinder, matching: find.byType(Wrap)),
        findsNothing,
      );
      expect(
        (tester.getCenter(badgeFinder).dy -
                tester.getCenter(find.text(poem.title)).dy)
            .abs(),
        lessThan(10),
      );
    });

    testWidgets('my badge appears in title row when custom and not inStudy', (
      tester,
    ) async {
      final poem = _poem(poemKey: 'user:42');
      await tester.pumpWidget(_wrap(PoemListTile(poem: poem, onTap: () {})));

      final badgeFinder = find.byKey(ValueKey('poem-my-badge-${poem.poemKey}'));
      expect(badgeFinder, findsOneWidget);
      expect(
        find.ancestor(of: badgeFinder, matching: find.byType(Wrap)),
        findsNothing,
      );
      expect(
        (tester.getCenter(badgeFinder).dy -
                tester.getCenter(find.text(poem.title)).dy)
            .abs(),
        lessThan(10),
      );
    });

    testWidgets('inStudy stays in title row and edited moves to bottom Wrap', (
      tester,
    ) async {
      final poem = _poem();
      await tester.pumpWidget(
        _wrap(
          PoemListTile(poem: poem, inStudy: true, isEdited: true, onTap: () {}),
        ),
      );

      final inStudyFinder = find.text('In study');
      final editedFinder = find.byKey(
        ValueKey('poem-edited-badge-${poem.poemKey}'),
      );

      expect(inStudyFinder, findsOneWidget);
      expect(editedFinder, findsOneWidget);
      expect(
        find.ancestor(of: inStudyFinder, matching: find.byType(Wrap)),
        findsNothing,
      );
      expect(
        find.ancestor(of: editedFinder, matching: find.byType(Wrap)),
        findsOneWidget,
      );
      expect(
        tester.getCenter(editedFinder).dy,
        greaterThan(tester.getCenter(inStudyFinder).dy),
      );
    });

    testWidgets(
      'inStudy stays in title row and my badge moves to bottom Wrap',
      (tester) async {
        final poem = _poem(poemKey: 'user:7');
        await tester.pumpWidget(
          _wrap(PoemListTile(poem: poem, inStudy: true, onTap: () {})),
        );

        final inStudyFinder = find.text('In study');
        final myFinder = find.byKey(ValueKey('poem-my-badge-${poem.poemKey}'));

        expect(inStudyFinder, findsOneWidget);
        expect(myFinder, findsOneWidget);
        expect(
          find.ancestor(of: inStudyFinder, matching: find.byType(Wrap)),
          findsNothing,
        );
        expect(
          find.ancestor(of: myFinder, matching: find.byType(Wrap)),
          findsOneWidget,
        );
        expect(
          tester.getCenter(myFinder).dy,
          greaterThan(tester.getCenter(inStudyFinder).dy),
        );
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
