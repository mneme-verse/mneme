import 'package:bloc/bloc.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/repository/poetry_repository.dart';

/// Author poems states: exactly one is visible at a time.
sealed class AuthorState {
  const AuthorState();
}

/// Nothing requested yet.
class AuthorInitial extends AuthorState {
  const AuthorInitial();
}

/// Poems are loading.
class AuthorLoading extends AuthorState {
  const AuthorLoading();
}

/// Poems ready to display.
class AuthorLoaded extends AuthorState {
  const AuthorLoaded(
    this.poems, {
    this.isDownloading = false,
    this.downloadError,
  });

  /// The author's poems.
  final List<Poem> poems;

  /// True while missing shards for this author are being downloaded.
  final bool isDownloading;

  /// Non-null if the latest offline download failed.
  final String? downloadError;

  /// Number of poems whose text is already cached locally.
  int get downloadedCount => poems.where((p) => p.bodyDownloaded).length;

  /// True when at least one poem still needs its body shard downloaded.
  bool get hasUndownloadedPoems => poems.any((p) => !p.bodyDownloaded);
}

/// Loading failed.
class AuthorError extends AuthorState {
  const AuthorError(this.message);

  /// Human-readable failure.
  final String message;
}

/// Loads one author's poems and supports downloading missing shards offline.
class AuthorCubit extends Cubit<AuthorState> {
  /// Creates an author loader over the poetry repository.
  AuthorCubit(this._poetry) : super(const AuthorInitial());

  final PoetryRepository _poetry;
  String? _authorName;

  /// Loads poems for [authorName].
  Future<void> load(String authorName) async {
    if (state is AuthorLoading) return;
    _authorName = authorName;
    emit(const AuthorLoading());
    try {
      emit(AuthorLoaded(await _poetry.getPoemsByAuthor(authorName)));
    } on Object catch (e) {
      emit(AuthorError(e.toString()));
    }
  }

  /// Downloads and merges all missing shards for the currently loaded author.
  Future<void> downloadAllPoems([String? authorName]) async {
    final target = authorName ?? _authorName;
    final current = state;
    if (target == null || current is! AuthorLoaded || current.isDownloading) {
      return;
    }
    emit(AuthorLoaded(current.poems, isDownloading: true));
    try {
      await _poetry.downloadAuthorPoems(target);
      final refreshed = await _poetry.getPoemsByAuthor(target);
      if (!isClosed) emit(AuthorLoaded(refreshed));
    } on Object catch (e) {
      if (!isClosed) {
        emit(AuthorLoaded(current.poems, downloadError: e.toString()));
      }
    }
  }
}
