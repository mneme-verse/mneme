import 'package:bloc/bloc.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/repository/poetry_repository.dart';

abstract class HomeState {}

class HomeInitial extends HomeState {}

class HomeLoading extends HomeState {}

class HomeLoaded extends HomeState {
  HomeLoaded(
    this.authors, {
    this.hasReachedMax = false,
    List<AuthorListItem>? authorItems,
    this.languageFilter,
  }) : authorItems =
           authorItems ??
           [
             for (final author in authors)
               AuthorListItem(author: author, language: languageFilter ?? ''),
           ];

  final List<Author> authors;
  final List<AuthorListItem> authorItems;
  final String? languageFilter;
  final bool hasReachedMax;
}

class HomeError extends HomeState {
  HomeError(this.message);
  final String message;
}

class HomeCubit extends Cubit<HomeState> {
  HomeCubit(this._poetryRepository, {this.multiLanguage = false})
    : super(HomeInitial());

  final PoetryRepository _poetryRepository;
  final bool multiLanguage;
  static const _limit = 20;
  String? _languageFilter;

  String? get languageFilter => _languageFilter;

  /// Filters authors by [language] (`null` means all active languages).
  Future<void> setLanguageFilter(String? language) {
    _languageFilter = language;
    return fetchAuthors();
  }

  Future<void> fetchAuthors({int offset = 0}) async {
    if (state is HomeLoading) return; // Prevent double load

    if (offset == 0) {
      emit(HomeLoading());
    }

    try {
      final filter = _languageFilter;
      final List<AuthorListItem> items;
      final List<Author> authors;
      if (!multiLanguage && filter == null) {
        authors = await _poetryRepository.getAuthors(
          offset: offset,
          // ignore: avoid_redundant_argument_values -- Explicitly requested by reviewer for clarity
          limit: _limit,
        );
        items = [
          for (final author in authors)
            AuthorListItem(author: author, language: ''),
        ];
      } else {
        items = await _poetryRepository.getAuthorItems(
          offset: offset,
          // ignore: avoid_redundant_argument_values -- Explicitly requested by reviewer for clarity
          limit: _limit,
          languages: filter == null ? null : <String>[filter],
        );
        authors = [for (final item in items) item.author];
      }

      if (offset == 0) {
        emit(
          HomeLoaded(
            authors,
            authorItems: items,
            languageFilter: filter,
            hasReachedMax: authors.length < _limit,
          ),
        );
      } else {
        if (state is HomeLoaded) {
          final current = state as HomeLoaded;
          emit(
            HomeLoaded(
              current.authors + authors,
              authorItems: current.authorItems + items,
              languageFilter: filter,
              hasReachedMax: authors.length < _limit,
            ),
          );
        }
      }
    } on Object catch (e) {
      // Catch Error as well as Exception: native/FFI failures (e.g. a
      // missing codec library) surface as Error and must not spin forever.
      emit(HomeError(e.toString()));
    }
  }
}
