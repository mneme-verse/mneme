import 'package:bloc/bloc.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';

/// One due poem review row (used when a poem card has no chunk rows yet).
typedef DueReview = ({int poemId, String title, String authorNames});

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

  StudyLoaded copyWith({required StudyTab activeTab}) {
    return StudyLoaded(
      due,
      dueChunks: dueChunks,
      mistakeChunks: mistakeChunks,
      unlearnedChunks: unlearnedChunks,
      activeTab: activeTab,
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
  /// Creates a study queue over the study and poetry repositories.
  StudyCubit(this._study, this._poetry) : super(const StudyInitial());

  final StudyRepository _study;
  final PoetryRepository _poetry;

  /// Switches the active filter tab without reloading from disk.
  void selectTab(StudyTab tab) {
    final current = state;
    if (current is! StudyLoaded || current.activeTab == tab) return;
    emit(current.copyWith(activeTab: tab));
  }

  /// Reloads due reviews, mistake chunks, and unlearned chunks.
  Future<void> load() async {
    if (state is StudyLoading) return;
    final previousTab = state is StudyLoaded
        ? (state as StudyLoaded).activeTab
        : StudyTab.due;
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
      final keys = await _study.duePoemKeys();

      Future<List<StudyChunkItem>> mapChunks(List<StudyChunk> rows) async {
        final items = <StudyChunkItem>[];
        for (final row in rows) {
          final poem = await resolvePoem(row.poemKey);
          if (poem == null) continue;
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

      final dueChunks = await mapChunks(dueChunkRows);
      final mistakeChunks = await mapChunks(mistakeRows);
      final unlearnedChunks = await mapChunks(unlearnedRows);

      final dueChunkPoemKeys = {for (final c in dueChunks) c.poemKey};
      final due = <DueReview>[];
      for (final key in keys) {
        if (dueChunkPoemKeys.contains(key)) continue;
        final poem = await resolvePoem(key);
        if (poem != null) {
          due.add(
            (poemId: poem.id, title: poem.title, authorNames: poem.authorNames),
          );
        }
      }

      emit(
        StudyLoaded(
          due,
          dueChunks: dueChunks,
          mistakeChunks: mistakeChunks,
          unlearnedChunks: unlearnedChunks,
          activeTab: previousTab,
        ),
      );
    } on Object catch (e) {
      emit(StudyError(e.toString()));
    }
  }
}
