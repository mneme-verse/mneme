import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:mneme/db/database.dart';
import 'package:mneme/features/import/user_poem_utils.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';

/// Reader states: exactly one is visible at a time.
sealed class ReaderState {
  const ReaderState();
}

/// Nothing requested yet.
class ReaderInitial extends ReaderState {
  const ReaderInitial();
}

/// Poem is loading.
class ReaderLoading extends ReaderState {
  const ReaderLoading();
}

/// Poem body shard is being downloaded on demand.
class ReaderDownloading extends ReaderState {
  const ReaderDownloading(this.poem);

  /// Catalog metadata for the poem being downloaded.
  final Poem poem;
}

/// Poem ready to display.
class ReaderLoaded extends ReaderState {
  const ReaderLoaded(
    this.poem, {
    this.isInStudy = false,
    this.isEditedCorpus = false,
    this.userSourceUrl,
    this.reviewIntervals = const <fsrs.Rating, Duration>{},
  });

  /// The displayed poem.
  final Poem poem;

  /// Whether this poem is enrolled in spaced repetition.
  final bool isInStudy;

  /// Whether this built-in corpus poem has a local user edit override.
  final bool isEditedCorpus;

  /// Optional source URL saved for a user-imported poem.
  final String? userSourceUrl;

  /// Optional FSRS interval previews for whole-poem grading.
  final Map<fsrs.Rating, Duration> reviewIntervals;
}

/// The requested poem does not exist.
class ReaderMissing extends ReaderState {
  const ReaderMissing();
}

/// Loading failed for any other reason.
class ReaderError extends ReaderState {
  const ReaderError(this.message);

  /// Human-readable failure.
  final String message;
}

/// Loads one poem for distraction-free reading, records recent history, lets
/// the learner enroll or remove it from spaced repetition, and in review mode
/// records an FSRS grade for it.
class ReaderCubit extends Cubit<ReaderState> {
  ReaderCubit(this._poetry, [this._study]) : super(const ReaderInitial());

  final PoetryRepository _poetry;
  final StudyRepository? _study;
  int? _lastPoemId;
  String? _lastLanguage;
  String? _lastPoemKey;

  void _safeEmit(ReaderState next) {
    if (!isClosed) emit(next);
  }

  /// Retries loading the most recently requested poem.
  Future<void> retry() async {
    final id = _lastPoemId;
    if (id == null) return;
    await load(id, language: _lastLanguage, poemKey: _lastPoemKey);
  }

  /// Loads the poem with [poemId] (disambiguated by [language] or [poemKey]
  /// when multiple language packs are active).
  Future<void> load(int poemId, {String? language, String? poemKey}) async {
    if (state is ReaderLoading) return;
    _lastPoemId = poemId;
    _lastLanguage = language;
    _lastPoemKey = poemKey;
    _safeEmit(const ReaderLoading());
    try {
      var poem = poemKey != null
          ? await _poetry.getPoemByKey(poemKey, language: language)
          : await _poetry.getPoemById(poemId, language: language);
      if (poem == null) {
        _safeEmit(const ReaderMissing());
        return;
      }
      final study = _study;
      final inStudyFuture = study != null
          ? study.isStudyingPoem(poem.poemKey)
          : Future<bool>.value(false);
      final isEditedFuture = (study != null && !isUserPoemKey(poem.poemKey))
          ? study.hasCorpusOverride(poem.poemKey)
          : Future<bool>.value(false);
      final userSourceUrlFuture = (study != null && isUserPoemKey(poem.poemKey))
          ? study.getUserPoemSourceUrl(poem.poemKey)
          : Future<String?>.value();
      if (!poem.bodyDownloaded && _poetry.shardLoader != null) {
        _safeEmit(ReaderDownloading(poem));
        final hydrated = await _poetry.ensurePoemBodyLoaded(
          poem,
          language: language,
        );
        if (hydrated != null) poem = hydrated;
      }
      final inStudy = await inStudyFuture;
      final isEditedCorpus = await isEditedFuture;
      final userSourceUrl = await userSourceUrlFuture;
      final intervals = (study != null && inStudy)
          ? await study.previewPoemIntervals(poem.poemKey)
          : const <fsrs.Rating, Duration>{};
      if (study != null) {
        try {
          unawaited(
            study
                .recordRecentPoem(
                  poemKey: poem.poemKey,
                  poemId: poem.id,
                  title: poem.title,
                  authorNames: poem.authorNames,
                  language: poem.language,
                )
                .catchError((Object _) {}),
          );
        } on Object catch (_) {}
      }
      _safeEmit(
        ReaderLoaded(
          poem,
          isInStudy: inStudy,
          isEditedCorpus: isEditedCorpus,
          userSourceUrl: userSourceUrl,
          reviewIntervals: intervals,
        ),
      );
    } on Object catch (e) {
      _safeEmit(ReaderError(e.toString()));
    }
  }

  /// Adds the loaded poem and its chunks to spaced repetition.
  ///
  /// No-op when no study repository is wired or the poem is not loaded.
  Future<bool> addToStudy() async {
    final current = state;
    final study = _study;
    if (current is! ReaderLoaded || study == null) return false;
    await study.addPoemToStudy(
      poemKey: current.poem.poemKey,
      poemBody: current.poem.body,
    );
    final intervals = await study.previewPoemIntervals(current.poem.poemKey);
    _safeEmit(
      ReaderLoaded(
        current.poem,
        isInStudy: true,
        isEditedCorpus: current.isEditedCorpus,
        userSourceUrl: current.userSourceUrl,
        reviewIntervals: intervals,
      ),
    );
    return true;
  }

  /// Removes the loaded poem and its chunks from spaced repetition.
  Future<bool> removeFromStudy() async {
    final current = state;
    final study = _study;
    if (current is! ReaderLoaded || study == null) return false;
    await study.removePoemFromStudy(current.poem.poemKey);
    _safeEmit(
      ReaderLoaded(
        current.poem,
        isEditedCorpus: current.isEditedCorpus,
        userSourceUrl: current.userSourceUrl,
      ),
    );
    return true;
  }

  /// Records [rating] for the loaded poem. No-op without a study repository.
  Future<void> grade(fsrs.Rating rating) async {
    final current = state;
    final study = _study;
    if (current is! ReaderLoaded || study == null) return;
    await study.submitReview(
      poemKey: current.poem.poemKey,
      rating: rating,
    );
  }
}
