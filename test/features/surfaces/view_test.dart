import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:material_ui/material_ui.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/seed_data.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/reader/cubit/reader_cubit.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/features/study/view/chunk_review_page.dart';
import 'package:mneme/features/study/view/study_page.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/download_manager_cubit.dart';
import 'package:mocktail/mocktail.dart';

class MockReaderCubit extends MockCubit<ReaderState> implements ReaderCubit {}

class MockStudyCubit extends MockCubit<StudyState> implements StudyCubit {}

class MockStudyRepository extends Mock implements StudyRepository {}

class MockDownloadManagerCubit extends MockCubit<DownloadManagerState>
    implements DownloadManagerCubit {}

/// Pumps [child] with Material localizations and the repositories pushed
/// routes resolve, mirroring the app root.
Future<void> pumpLocalized(
  WidgetTester tester,
  Widget child, {
  PoetryRepository? poetry,
  StudyRepository? study,
  Locale? locale,
  TextScaler? textScaler,
}) {
  final home = MaterialApp(
    locale: locale,
    localizationsDelegates: appLocalizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    builder: textScaler == null
        ? null
        : (context, inner) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: textScaler),
            child: inner!,
          ),
    home: child,
  );
  if (poetry == null && study == null) return tester.pumpWidget(home);
  return tester.pumpWidget(
    MultiRepositoryProvider(
      providers: [
        if (poetry != null) RepositoryProvider.value(value: poetry),
        if (study != null) RepositoryProvider.value(value: study),
      ],
      child: home,
    ),
  );
}

void main() {
  // Registered once for the whole file: mocktail fallbacks are global,
  // and shuffled test order must never depend on another group's setUp.
  setUpAll(() => registerFallbackValue(fsrs.Rating.good));

  group('ReaderView', () {
    late ReaderCubit cubit;

    setUp(() {
      cubit = MockReaderCubit();
    });

    testWidgets('shows poem title and body when loaded', (tester) async {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await seedDatabase(db, language: 'en');
      final poem = await PoetryRepository(db).getPoemById(1);
      whenListen(
        cubit,
        const Stream<ReaderState>.empty(),
        initialState: ReaderLoaded(poem!),
      );
      await pumpLocalized(
        tester,
        BlocProvider.value(
          value: cubit,
          child: const ReaderView(reviewMode: false),
        ),
      );
      expect(find.text('The Raven'), findsOneWidget);
      expect(find.textContaining('midnight dreary'), findsOneWidget);
    });

    testWidgets('missing and error states render messages', (tester) async {
      whenListen(
        cubit,
        const Stream<ReaderState>.empty(),
        initialState: const ReaderMissing(),
      );
      await pumpLocalized(
        tester,
        BlocProvider.value(
          value: cubit,
          child: const ReaderView(reviewMode: false),
        ),
      );
      expect(find.text('Poem not found'), findsOneWidget);
    });

    testWidgets('error state renders the message', (tester) async {
      whenListen(
        cubit,
        const Stream<ReaderState>.empty(),
        initialState: const ReaderError('db gone'),
      );
      await pumpLocalized(
        tester,
        BlocProvider.value(
          value: cubit,
          child: const ReaderView(reviewMode: false),
        ),
      );
      expect(find.text('db gone'), findsOneWidget);
    });

    testWidgets('grade button records the rating', (tester) async {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await seedDatabase(db, language: 'en');
      final poem = await PoetryRepository(db).getPoemById(1);
      whenListen(
        cubit,
        const Stream<ReaderState>.empty(),
        initialState: ReaderLoaded(poem!),
      );
      when(() => cubit.grade(any())).thenAnswer((_) async {});
      await pumpLocalized(
        tester,
        BlocProvider.value(
          value: cubit,
          child: const ReaderView(reviewMode: true),
        ),
      );
      await tester.tap(find.text('Good'));
      verify(() => cubit.grade(fsrs.Rating.good)).called(1);
    });

    testWidgets('add to study button enrolls poem and shows confirmation', (
      tester,
    ) async {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await seedDatabase(db, language: 'en');
      final poem = await PoetryRepository(db).getPoemById(1);
      whenListen(
        cubit,
        const Stream<ReaderState>.empty(),
        initialState: ReaderLoaded(poem!),
      );
      when(() => cubit.addToStudy()).thenAnswer((_) async => true);
      await pumpLocalized(
        tester,
        BlocProvider.value(
          value: cubit,
          child: const ReaderView(reviewMode: false),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('reader-study-button')));
      await tester.pump();
      verify(() => cubit.addToStudy()).called(1);
      expect(find.text('Added to spaced repetition'), findsOneWidget);
    });

    testWidgets(
      'shows practice button in app bar without in study chip when enrolled',
      (tester) async {
        driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        await seedDatabase(db, language: 'en');
        final poem = await PoetryRepository(db).getPoemById(1);
        whenListen(
          cubit,
          const Stream<ReaderState>.empty(),
          initialState: ReaderLoaded(poem!, isInStudy: true),
        );
        await pumpLocalized(
          tester,
          BlocProvider.value(
            value: cubit,
            child: const ReaderView(reviewMode: false),
          ),
        );
        expect(
          find.byKey(const ValueKey('reader-in-study-chip')),
          findsNothing,
        );
        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.byKey(const ValueKey('reader-practice-button')),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.byType(FilledButton),
          ),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('reader-study-button')), findsNothing);
      },
    );

    testWidgets(
      'shows add to study OutlinedButton in app bar when unenrolled',
      (tester) async {
        driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        await seedDatabase(db, language: 'en');
        final poem = await PoetryRepository(db).getPoemById(1);
        whenListen(
          cubit,
          const Stream<ReaderState>.empty(),
          initialState: ReaderLoaded(poem!),
        );
        await pumpLocalized(
          tester,
          BlocProvider.value(
            value: cubit,
            child: const ReaderView(reviewMode: false),
          ),
        );
        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.byKey(const ValueKey('reader-study-button')),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.byType(OutlinedButton),
          ),
          findsOneWidget,
        );
        expect(find.text('Add to study'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('reader-practice-button')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'collapses app bar study button to icon on narrow width with large text',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        await seedDatabase(db, language: 'en');
        final poem = await PoetryRepository(db).getPoemById(1);
        final dlCubit = MockDownloadManagerCubit();
        final activeState = DownloadManagerState(
          tasks: {
            'fts-en': DownloadTask(
              id: 'fts-en',
              kind: DownloadTaskKind.fts,
              language: 'en',
              status: DownloadTaskStatus.downloading,
              priority: DownloadPriority.fts,
              createdAt: DateTime(2026),
              receivedBytes: 50,
              totalBytes: 100,
            ),
          },
        );
        final dlController = StreamController<DownloadManagerState>.broadcast();
        addTearDown(dlController.close);
        whenListen(
          dlCubit,
          dlController.stream,
          initialState: activeState,
        );
        whenListen(
          cubit,
          const Stream<ReaderState>.empty(),
          initialState: ReaderLoaded(poem!),
        );
        when(() => cubit.addToStudy()).thenAnswer((_) async => true);
        await pumpLocalized(
          tester,
          MultiBlocProvider(
            providers: [
              BlocProvider<ReaderCubit>.value(value: cubit),
              BlocProvider<DownloadManagerCubit>.value(value: dlCubit),
            ],
            child: const ReaderView(reviewMode: false),
          ),
          textScaler: const TextScaler.linear(1.5),
        );
        final iconBtn = find.descendant(
          of: find.byType(AppBar),
          matching: find.byKey(const ValueKey('reader-study-button')),
        );
        expect(iconBtn, findsOneWidget);
        expect(tester.widget(iconBtn), isA<IconButton>());
        expect(find.byTooltip('Add to study'), findsOneWidget);
        await tester.tap(iconBtn);
        await tester.pump();
        verify(() => cubit.addToStudy()).called(1);

        dlController.add(const DownloadManagerState());
        await tester.pump();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'collapses app bar practice button to icon on narrow width',
      (tester) async {
        tester.view.physicalSize = const Size(260, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        await seedDatabase(db, language: 'en');
        final poetry = PoetryRepository(db);
        final poem = (await poetry.getPoemById(1))!;
        final studyDb = StudyDatabase(NativeDatabase.memory());
        addTearDown(studyDb.close);
        final studyRepo = StudyRepository(studyDb);
        await studyRepo.addPoemToStudy(
          poemKey: poem.poemKey,
          poemBody: poem.body,
        );
        whenListen(
          cubit,
          const Stream<ReaderState>.empty(),
          initialState: ReaderLoaded(poem, isInStudy: true),
        );
        await pumpLocalized(
          tester,
          BlocProvider.value(
            value: cubit,
            child: const ReaderView(reviewMode: false),
          ),
          poetry: poetry,
          study: studyRepo,
          textScaler: const TextScaler.linear(1.5),
        );
        final iconBtn = find.descendant(
          of: find.byType(AppBar),
          matching: find.byKey(const ValueKey('reader-practice-button')),
        );
        expect(iconBtn, findsOneWidget);
        expect(tester.widget(iconBtn), isA<IconButton>());
        expect(find.byTooltip('Practice'), findsOneWidget);
        await tester.tap(iconBtn);
        await tester.pumpAndSettle();
        expect(find.byType(ChunkReviewPage), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('hides study and practice buttons in reviewMode', (
      tester,
    ) async {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await seedDatabase(db, language: 'en');
      final poem = await PoetryRepository(db).getPoemById(1);
      whenListen(
        cubit,
        const Stream<ReaderState>.empty(),
        initialState: ReaderLoaded(poem!, isInStudy: true),
      );
      await pumpLocalized(
        tester,
        BlocProvider.value(
          value: cubit,
          child: const ReaderView(reviewMode: true),
        ),
      );
      expect(find.byKey(const ValueKey('reader-study-button')), findsNothing);
      expect(
        find.byKey(const ValueKey('reader-practice-button')),
        findsNothing,
      );

      await pumpLocalized(
        tester,
        Scaffold(
          body: BlocProvider.value(
            value: cubit,
            child: const ReaderView(reviewMode: true, embedded: true),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('reader-study-button')), findsNothing);
      expect(
        find.byKey(const ValueKey('reader-practice-button')),
        findsNothing,
      );
    });

    testWidgets('uses short Russian study and practice labels in app bar', (
      tester,
    ) async {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await seedDatabase(db, language: 'en');
      final poem = await PoetryRepository(db).getPoemById(1);
      whenListen(
        cubit,
        const Stream<ReaderState>.empty(),
        initialState: ReaderLoaded(poem!),
      );
      await pumpLocalized(
        tester,
        BlocProvider.value(
          value: cubit,
          child: const ReaderView(reviewMode: false),
        ),
        locale: const Locale('ru'),
      );
      expect(find.text('Изучать'), findsOneWidget);

      final enrolledCubit = MockReaderCubit();
      whenListen(
        enrolledCubit,
        const Stream<ReaderState>.empty(),
        initialState: ReaderLoaded(poem, isInStudy: true),
      );
      await pumpLocalized(
        tester,
        BlocProvider<ReaderCubit>.value(
          value: enrolledCubit,
          child: const ReaderView(reviewMode: false),
        ),
        locale: const Locale('ru'),
      );
      expect(find.text('Повторять'), findsOneWidget);
    });

    testWidgets(
      'embedded desktop toolbar adapts study button across widths and search',
      (tester) async {
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        tester.view.devicePixelRatio = 1.0;

        driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        await seedDatabase(db, language: 'en');
        final poem = await PoetryRepository(db).getPoemById(1);
        whenListen(
          cubit,
          const Stream<ReaderState>.empty(),
          initialState: ReaderLoaded(poem!, isInStudy: true),
        );

        Future<void> pumpEmbedded(Size size) async {
          tester.view.physicalSize = size;
          await pumpLocalized(
            tester,
            Scaffold(
              body: BlocProvider.value(
                value: cubit,
                child: const ReaderView(reviewMode: false, embedded: true),
              ),
            ),
          );
          await tester.pump();
        }

        // Wide pane (720px): labeled button beside SearchBar.
        await pumpEmbedded(const Size(720, 800));
        final btn = find.byKey(const ValueKey('reader-practice-button'));
        expect(btn, findsOneWidget);
        expect(tester.widget(btn), isA<FilledButton>());
        expect(find.text('Practice'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Narrow pane (420px): collapses to IconButton with no overflow.
        await pumpEmbedded(const Size(420, 800));
        expect(tester.widget(btn), isA<IconButton>());
        expect(find.byTooltip('Practice'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Mid-width pane (600px): labeled when empty, icon when searching.
        await pumpEmbedded(const Size(600, 800));
        expect(tester.widget(btn), isA<FilledButton>());
        expect(find.text('Practice'), findsOneWidget);

        await tester.enterText(
          find.byKey(const ValueKey('reader-search-input')),
          'midnight',
        );
        await tester.pump();
        expect(tester.widget(btn), isA<IconButton>());
        expect(find.byTooltip('Practice'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
    testWidgets('author names are clickable when onAuthorTap is supplied', (
      tester,
    ) async {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await seedDatabase(db, language: 'en');
      final poem = (await PoetryRepository(db).getPoemById(1))!;
      final multiAuthor = poem.copyWith(authorNames: 'Author One, Author Two');
      whenListen(
        cubit,
        const Stream<ReaderState>.empty(),
        initialState: ReaderLoaded(multiAuthor),
      );
      final tapped = <String>[];
      await pumpLocalized(
        tester,
        BlocProvider.value(
          value: cubit,
          child: ReaderView(reviewMode: false, onAuthorTap: tapped.add),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('reader-author-link')));
      await tester.tap(find.byKey(const ValueKey('reader-author-link-1')));
      expect(tapped, ['Author One', 'Author Two']);
    });

    testWidgets('onStudyChanged fires when adding to study', (tester) async {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await seedDatabase(db, language: 'en');
      final poem = (await PoetryRepository(db).getPoemById(1))!;
      whenListen(
        cubit,
        const Stream<ReaderState>.empty(),
        initialState: ReaderLoaded(poem),
      );
      when(() => cubit.addToStudy()).thenAnswer((_) async => true);
      var changed = 0;
      await pumpLocalized(
        tester,
        BlocProvider.value(
          value: cubit,
          child: ReaderView(reviewMode: false, onStudyChanged: () => changed++),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('reader-study-button')));
      await tester.pump();
      expect(changed, 1);
    });

    testWidgets('shows PoeTree attribution, poem URL, and Zenodo DOI URL', (
      tester,
    ) async {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await seedDatabase(db, language: 'en');
      final poem = (await PoetryRepository(db).getPoemById(1))!.copyWith(
        poemKey: 'poetree:ru:pu3-188',
        language: 'ru',
        poetreeId: const Value(39044),
      );
      whenListen(
        cubit,
        const Stream<ReaderState>.empty(),
        initialState: ReaderLoaded(poem),
      );
      await pumpLocalized(
        tester,
        BlocProvider.value(
          value: cubit,
          child: const ReaderView(reviewMode: false),
        ),
      );
      expect(
        find.byKey(const ValueKey('reader-source-attribution')),
        findsOneWidget,
      );
      expect(
        find.text('Source: PoeTree corpus · CC BY-SA 4.0'),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('reader-source-poem-url-link')),
        findsOneWidget,
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('reader-source-poem-url-link')),
      );
      await tester.tap(
        find.byKey(const ValueKey('reader-source-poem-url-link')),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('https://poetree.org/browser/poem?corpus=ru&id=39044'),
        findsOneWidget,
      );
      expect(
        find.text('https://doi.org/10.5281/zenodo.17414036'),
        findsOneWidget,
      );
      expect(find.textContaining('ru.wikisource.org'), findsNothing);
    });

    testWidgets('shows Russian Wikisource attribution and curid URL', (
      tester,
    ) async {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await seedDatabase(db, language: 'en');
      final poem = (await PoetryRepository(db).getPoemById(1))!
          .copyWith(poemKey: 'wikisource:ru:ws-42', language: 'ru');
      whenListen(
        cubit,
        const Stream<ReaderState>.empty(),
        initialState: ReaderLoaded(poem),
      );
      await pumpLocalized(
        tester,
        BlocProvider.value(
          value: cubit,
          child: const ReaderView(reviewMode: false),
        ),
      );
      expect(
        find.byKey(const ValueKey('reader-source-attribution')),
        findsOneWidget,
      );
      expect(
        find.text('Source: Russian Wikisource · CC BY-SA 4.0 / Public Domain'),
        findsOneWidget,
      );
      expect(find.text('https://ru.wikisource.org/?curid=42'), findsOneWidget);
    });

    testWidgets('shows English Wikisource attribution and curid URL', (
      tester,
    ) async {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await seedDatabase(db, language: 'en');
      final poem = (await PoetryRepository(db).getPoemById(1))!
          .copyWith(poemKey: 'wikisource:en:ws-608877', language: 'en');
      whenListen(
        cubit,
        const Stream<ReaderState>.empty(),
        initialState: ReaderLoaded(poem),
      );
      await pumpLocalized(
        tester,
        BlocProvider.value(
          value: cubit,
          child: const ReaderView(reviewMode: false),
        ),
      );
      expect(
        find.byKey(const ValueKey('reader-source-attribution')),
        findsOneWidget,
      );
      expect(
        find.text('Source: English Wikisource · CC BY-SA 4.0 / Public Domain'),
        findsOneWidget,
      );
      expect(
        find.text('https://en.wikisource.org/?curid=608877'),
        findsOneWidget,
      );
    });

    testWidgets('hides source attribution for user-imported poems', (
      tester,
    ) async {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await seedDatabase(db, language: 'en');
      final poem = (await PoetryRepository(db).getPoemById(1))!
          .copyWith(poemKey: 'user:deadbeef');
      whenListen(
        cubit,
        const Stream<ReaderState>.empty(),
        initialState: ReaderLoaded(poem),
      );
      await pumpLocalized(
        tester,
        BlocProvider.value(
          value: cubit,
          child: const ReaderView(reviewMode: false),
        ),
      );
      expect(
        find.byKey(const ValueKey('reader-source-attribution')),
        findsNothing,
      );
    });
  });

  group('StudyView', () {
    late StudyCubit cubit;

    setUp(() => cubit = MockStudyCubit());

    testWidgets('queue failure renders the message', (tester) async {
      whenListen(
        cubit,
        const Stream<StudyState>.empty(),
        initialState: const StudyError('db gone'),
      );
      await pumpLocalized(
        tester,
        BlocProvider.value(value: cubit, child: const StudyView()),
      );
      expect(find.text('db gone'), findsOneWidget);
    });

    testWidgets('empty queue explains nothing is due', (tester) async {
      whenListen(
        cubit,
        const Stream<StudyState>.empty(),
        initialState: const StudyLoaded([]),
      );
      await pumpLocalized(
        tester,
        BlocProvider.value(value: cubit, child: const StudyView()),
      );
      expect(find.text('Nothing due'), findsOneWidget);
      expect(const StudyLoaded([]).totalDueCount, 0);
    });
  });

  group('StudyView navigation', () {
    testWidgets('tapping a due row opens the review reader', (tester) async {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await seedDatabase(db, language: 'en');
      final poetry = PoetryRepository(db);
      final StudyCubit cubit = MockStudyCubit();
      when(cubit.load).thenAnswer((_) async {});
      final study = MockStudyRepository();
      registerFallbackValue(fsrs.Rating.good);
      when(() => study.isStudyingPoem(any())).thenAnswer((_) async => true);
      when(
        () => study.hasCorpusOverride(any()),
      ).thenAnswer((_) async => false);
      when(
        () => study.getUserPoemSourceUrl(any()),
      ).thenAnswer((_) async => null);
      when(
        () => study.previewPoemIntervals(any()),
      ).thenAnswer((_) async => const {});
      when(
        () => study.submitReview(
          poemKey: any(named: 'poemKey'),
          rating: any(named: 'rating'),
        ),
      ).thenAnswer(
        (_) async => (
          card: fsrs.Card(cardId: 1),
          log: fsrs.ReviewLog(
            cardId: 1,
            rating: fsrs.Rating.good,
            reviewDateTime: DateTime.utc(2026, 9, 13),
          ),
        ),
      );
      whenListen(
        cubit,
        const Stream<StudyState>.empty(),
        initialState: const StudyLoaded([
          (
            poemId: 1,
            title: 'The Raven',
            authorNames: 'Edgar Allan Poe',
            poemKey: 'poetree:en:raven',
            language: 'en',
          ),
        ]),
      );
      await pumpLocalized(
        tester,
        BlocProvider.value(value: cubit, child: const StudyView()),
        poetry: poetry,
        study: study,
      );
      await tester.tap(find.text('The Raven'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Good'));
      await tester.pumpAndSettle();
      verify(
        () => study.submitReview(
          poemKey: 'poetree:en:raven',
          rating: fsrs.Rating.good,
        ),
      ).called(1);
    });
  });

  group('StudyView back navigation', () {
    testWidgets('leaving without grading skips the reload', (tester) async {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await seedDatabase(db, language: 'en');
      final poetry = PoetryRepository(db);
      final StudyCubit cubit = MockStudyCubit();
      final study = MockStudyRepository();
      when(() => study.isStudyingPoem(any())).thenAnswer((_) async => true);
      when(
        () => study.submitReview(
          poemKey: any(named: 'poemKey'),
          rating: any(named: 'rating'),
        ),
      ).thenAnswer(
        (_) async => (
          card: fsrs.Card(cardId: 1),
          log: fsrs.ReviewLog(
            cardId: 1,
            rating: fsrs.Rating.good,
            reviewDateTime: DateTime.utc(2026, 9, 13),
          ),
        ),
      );
      var loads = 0;

      Future<void> countLoad(_) async {
        loads++;
      }

      whenListen(
        cubit,
        const Stream<StudyState>.empty(),
        initialState: const StudyLoaded([
          (
            poemId: 1,
            title: 'The Raven',
            authorNames: 'Edgar Allan Poe',
            poemKey: 'poetree:en:raven',
            language: 'en',
          ),
        ]),
      );
      when(cubit.load).thenAnswer(countLoad);
      await pumpLocalized(
        tester,
        BlocProvider.value(value: cubit, child: const StudyView()),
        poetry: poetry,
        study: MockStudyRepository(),
      );
      await tester.tap(find.text('The Raven'));
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(loads, 0);
    });
  });

  group('ReaderPage', () {
    test('route carries poem id and review mode', () {
      final route = ReaderPage.route(poemId: 7, reviewMode: true);
      expect(route, isA<MaterialPageRoute<bool>>());
    });
  });
}
