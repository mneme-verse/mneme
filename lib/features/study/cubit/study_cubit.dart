import 'package:bloc/bloc.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';

/// One due poem review row (used when a poem card has no chunk rows yet).
typedef DueReview = ({
  int poemId,
  String title,
  String authorNames,
  String poemKey,
  String language,
});

/// Filter tabs on the study screen.
enum StudyTab {
  /// Chunks and poems currently due for FSRS review.
  due,

  /// Chunks where the learner made mistakes during recitation.
  mistakes,

  /// Chunks not yet cleanly recited or still being learned.
  unlearned,
}

/// One study chunk enriched with its parent poem metadata for display and
/// interactive checking.
class StudyChunkItem {
  const StudyChunkItem({
    required this.chunkId,
    required this.poemId,
    required this.poemKey,
    required this.poemTitle,
    required this.authorNames,
    required this.language,
    required this.poemBody,
    required this.chunkIndex,
    required this.startToken,
    required this.endToken,
    required this.startLine,
    required this.endLine,
    required this.excerpt,
    required this.status,
    required this.wrongWordsCount,
    required this.totalWordsCount,
    required this.lastScore,
    required this.mistakes,
  });

  final int chunkId;
  final int poemId;
  final String poemKey;
  final String poemTitle;
  final String authorNames;
  final String language;
  final String poemBody;
  final int chunkIndex;
  final int startToken;
  final int endToken;
  final int startLine;
  final int endLine;
  final String excerpt;
  final StudyChunkStatus status;
  final int wrongWordsCount;
  final int totalWordsCount;
  final double lastScore;
  final List<SavedWordMistake> mistakes;

  /// Returns a copy updated from a refreshed [StudyChunk] database row.
  StudyChunkItem copyFromChunk(StudyChunk row) {
    return StudyChunkItem(
      chunkId: row.id,
      poemId: poemId,
      poemKey: poemKey,
      poemTitle: poemTitle,
      authorNames: authorNames,
      language: language,
      poemBody: poemBody,
      chunkIndex: row.chunkIndex,
      startToken: row.startToken,
      endToken: row.endToken,
      startLine: row.startLine,
      endLine: row.endLine,
      excerpt: row.excerpt,
      status: StudyChunkStatus.fromValue(row.status),
      wrongWordsCount: row.wrongWordsCount,
      totalWordsCount: row.totalWordsCount,
      lastScore: row.lastScore,
      mistakes: decodeMistakesJson(row.lastMistakesJson),
    );
  }
}

/// Study queue states: exactly one is visible at a time.
sealed class StudyState {
  const StudyState();
}

/// Nothing requested yet.
class StudyInitial extends StudyState {
  const StudyInitial();
}

/// Study queues are loading.
class StudyLoading extends StudyState {
  const StudyLoading();
}

/// Study queues ready.
class StudyLoaded extends StudyState {
  const StudyLoaded(
    this.due, {
    this.dueChunks = const [],
    this.mistakeChunks = const [],
    this.unlearnedChunks = const [],
    this.activeTab = StudyTab.due,
    this.pausedCount = 0,
    this.stats,
    this.hiddenNewChunksCount = 0,
    this.editedCorpusPoemKeys = const <String>{},
  });

  /// Due poem-level reviews, earliest first.
  final List<DueReview> due;

  /// Due chunk reviews, earliest first.
  final List<StudyChunkItem> dueChunks;

  /// Chunks with mistakes from recitation, most mistakes first.
  final List<StudyChunkItem> mistakeChunks;

  /// Chunks still unlearned, earliest due first.
  final List<StudyChunkItem> unlearnedChunks;

  /// Currently selected tab.
  final StudyTab activeTab;

  /// Number of stored study items whose language is currently disabled.
  final int pausedCount;

  /// Compact daily review, streak, and overall mastery stats.
  final StudyStats? stats;

  /// Number of new chunks deferred from today's due queue by daily pacing.
  final int hiddenNewChunksCount;

  /// Built-in corpus poem keys that have local user edit overrides.
  final Set<String> editedCorpusPoemKeys;

  /// Total items currently due across chunks and whole poems.
  int get totalDueCount => dueChunks.length + due.length;

  StudyLoaded copyWith({required StudyTab activeTab}) {
    return StudyLoaded(
      due,
      dueChunks: dueChunks,
      mistakeChunks: mistakeChunks,
      unlearnedChunks: unlearnedChunks,
      activeTab: activeTab,
      pausedCount: pausedCount,
      stats: stats,
      hiddenNewChunksCount: hiddenNewChunksCount,
      editedCorpusPoemKeys: editedCorpusPoemKeys,
    );
  }
}

/// The queue failed to load.
class StudyError extends StudyState {
  const StudyError(this.message);

  /// Human-readable failure.
  final String message;
}

/// Loads FSRS due queues, mistake chunks, and unlearned chunks with poem
/// metadata for display.
class StudyCubit extends Cubit<StudyState> {
  StudyCubit(
    this._study,
    this._poetry, {
    this.activeLanguages,
    this.initialTab = StudyTab.due,
    this.dailyNewChunkLimit = AppPreferencesCubit.defaultDailyNewChunkLimit,
  }) : super(const StudyInitial());

  final StudyRepository _study;
  final PoetryRepository _poetry;
  final List<String>? activeLanguages;
  final StudyTab initialTab;
  final int dailyNewChunkLimit;
  int _extraNewChunksToday = 0;
  bool _loading = false;
  bool _reloadPending = false;
  List<String>? _pendingLanguages;

  /// Unlocks one additional batch of new chunks for the current session.
  Future<void> unlockMoreNewChunks() {
    _extraNewChunksToday += dailyNewChunkLimit;
    return load();
  }

  /// Switches the active filter tab without reloading from disk.
  void selectTab(StudyTab tab) {
    final current = state;
    if (current is! StudyLoaded || current.activeTab == tab) return;
    emit(current.copyWith(activeTab: tab));
  }

  /// Removes a single chunk from study and reloads the queue if deleted.
  Future<bool> removeChunk(int chunkId) async {
    final removed = await _study.removeChunkFromStudy(chunkId);
    if (removed) await load();
    return removed;
  }

  /// Removes a poem and all its chunks from study, then reloads the queue.
  Future<void> removePoem(String poemKey) async {
    await _study.removePoemFromStudy(poemKey);
    await load();
  }

  /// Reloads due reviews, mistake chunks, and unlearned chunks.
  Future<void> load({List<String>? languages}) async {
    if (_loading) {
      _reloadPending = true;
      _pendingLanguages = languages;
      return;
    }
    _loading = true;
    final previousTab = state is StudyLoaded
        ? (state as StudyLoaded).activeTab
        : initialTab;
    final filterLangs = languages ?? activeLanguages;
    emit(const StudyLoading());
    try {
      final poemCache = <String, Poem?>{};
      Future<Poem?> resolvePoem(String poemKey) async {
        if (poemCache.containsKey(poemKey)) return poemCache[poemKey];
        final poem = await _poetry.getPoemByKey(poemKey);
        poemCache[poemKey] = poem;
        return poem;
      }

      var dueChunkRows = await _study.studyChunks(dueOnly: true);
      var mistakeRows = await _study.studyChunks(
        status: StudyChunkStatus.mistake,
      );
      var unlearnedRows = await _study.studyChunks(
        status: StudyChunkStatus.unlearned,
      );
      final chunkPoemKeys = <String>{
        for (final row in dueChunkRows) row.poemKey,
        for (final row in mistakeRows) row.poemKey,
        for (final row in unlearnedRows) row.poemKey,
      };
      var syncedAny = false;
      for (final poemKey in chunkPoemKeys) {
        final poem = await resolvePoem(poemKey);
        if (poem == null) continue;
        if (await _study.syncPoemChunks(
          poemKey: poem.poemKey,
          poemBody: poem.body,
        )) {
          syncedAny = true;
        }
      }
      if (syncedAny) {
        dueChunkRows = await _study.studyChunks(dueOnly: true);
        mistakeRows = await _study.studyChunks(
          status: StudyChunkStatus.mistake,
        );
        unlearnedRows = await _study.studyChunks(
          status: StudyChunkStatus.unlearned,
        );
      }
      final stats = await _study.getStudyStats();
      final editedCorpusKeys = await _study.overriddenCorpusPoemKeys();
      final keys = await _study.duePoemKeys();

      var pausedCount = 0;
      final countedPaused = <String>{};
      bool isAllowed(Poem? poem, String poemKey) {
        if (poem == null) {
          if (filterLangs != null && filterLangs.isNotEmpty) {
            if (countedPaused.add(poemKey)) pausedCount++;
          }
          return false;
        }
        if (filterLangs != null &&
            filterLangs.isNotEmpty &&
            !filterLangs.contains(poem.language)) {
          if (countedPaused.add(poemKey)) pausedCount++;
          return false;
        }
        return true;
      }

      final allowedDueRows = <StudyChunk>[];
      final dueChunkPoemKeys = <String>{};
      for (final row in dueChunkRows) {
        final poem = await resolvePoem(row.poemKey);
        if (!isAllowed(poem, row.poemKey) || poem == null) continue;
        allowedDueRows.add(row);
        dueChunkPoemKeys.add(poem.poemKey);
      }

      final pacedDue = applyDailyNewChunkPacing(
        allowedDueRows,
        dailyLimit: dailyNewChunkLimit,
        newLearnedToday: stats.newLearnedToday,
        extraAllowance: _extraNewChunksToday,
      );

      Future<List<StudyChunkItem>> mapChunks(List<StudyChunk> rows) async {
        final items = <StudyChunkItem>[];
        for (final row in rows) {
          final poem = await resolvePoem(row.poemKey);
          if (!isAllowed(poem, row.poemKey) || poem == null) continue;
          items.add(
            StudyChunkItem(
              chunkId: row.id,
              poemId: poem.id,
              poemKey: poem.poemKey,
              poemTitle: poem.title,
              authorNames: poem.authorNames,
              language: poem.language,
              poemBody: poem.body,
              chunkIndex: row.chunkIndex,
              startToken: row.startToken,
              endToken: row.endToken,
              startLine: row.startLine,
              endLine: row.endLine,
              excerpt: row.excerpt,
              status: StudyChunkStatus.fromValue(row.status),
              wrongWordsCount: row.wrongWordsCount,
              totalWordsCount: row.totalWordsCount,
              lastScore: row.lastScore,
              mistakes: decodeMistakesJson(row.lastMistakesJson),
            ),
          );
        }
        return items;
      }

      final dueChunks = await mapChunks(pacedDue.allowed);
      final mistakeChunks = await mapChunks(mistakeRows);
      final unlearnedChunks = await mapChunks(unlearnedRows);

      final due = <DueReview>[];
      for (final key in keys) {
        if (dueChunkPoemKeys.contains(key)) continue;
        final poem = await resolvePoem(key);
        if (isAllowed(poem, key) && poem != null) {
          due.add((
            poemId: poem.id,
            title: poem.title,
            authorNames: poem.authorNames,
            poemKey: poem.poemKey,
            language: poem.language,
          ));
        }
      }

      _safeEmit(
        StudyLoaded(
          due,
          dueChunks: dueChunks,
          mistakeChunks: mistakeChunks,
          unlearnedChunks: unlearnedChunks,
          activeTab: previousTab,
          pausedCount: pausedCount,
          stats: stats,
          hiddenNewChunksCount: pacedDue.hiddenNewCount,
          editedCorpusPoemKeys: editedCorpusKeys,
        ),
      );
    } on Object catch (e) {
      _safeEmit(StudyError(e.toString()));
    } finally {
      _loading = false;
      if (_reloadPending && !isClosed) {
        final nextLanguages = _pendingLanguages;
        _reloadPending = false;
        _pendingLanguages = null;
        await load(languages: nextLanguages);
      }
    }
  }

  void _safeEmit(StudyState next) {
    if (!isClosed) emit(next);
  }
}
