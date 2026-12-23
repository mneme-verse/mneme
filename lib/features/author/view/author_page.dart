import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/features/author/cubit/author_cubit.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/repository/poetry_repository.dart';

/// Standalone screen showing one author's poems.
class AuthorPage extends StatelessWidget {
  const AuthorPage({required this.authorName, this.language, super.key});

  /// Display name of the author.
  final String authorName;

  /// Optional corpus language filter.
  final String? language;

  /// Opens the poems of [authorName].
  static Route<void> route({required String authorName, String? language}) {
    return MaterialPageRoute<void>(
      builder: (_) => AuthorPage(authorName: authorName, language: language),
    );
  }

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (context) => AuthorCubit(context.read<PoetryRepository>())
        // ignore: discarded_futures -- fire and forget
        ..load(authorName),
      child: AuthorView(authorName: authorName, language: language),
    );
  }
}

/// Author body; separated for testability.
class AuthorView extends StatelessWidget {
  const AuthorView({required this.authorName, this.language, super.key});

  final String authorName;
  final String? language;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(authorName)),
      body: const AuthorPoemsBody(),
    );
  }
}

/// Reusable poems list used by both [AuthorView] and the Desktop Library
/// detail pane.
class AuthorPoemsBody extends StatelessWidget {
  const AuthorPoemsBody({this.header, this.onPoemSelected, super.key});

  /// Optional author title header shown in two-pane mode.
  final Widget? header;

  /// Optional callback invoked when a poem is tapped.
  final void Function(int poemId, String poemKey, String language)?
  onPoemSelected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return BlocBuilder<AuthorCubit, AuthorState>(
      builder: (context, state) {
        return switch (state) {
          AuthorInitial() || AuthorLoading() => const Center(
            child: CircularProgressIndicator(),
          ),
          AuthorError(:final message) => Center(child: Text(message)),
          AuthorLoaded(:final poems) => ListView.separated(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            itemCount: poems.length + (header != null ? 1 : 0),
            separatorBuilder: (_, index) => (header != null && index == 0)
                ? const SizedBox(height: 8)
                : const SizedBox(height: 6),
            itemBuilder: (context, index) {
              if (header != null && index == 0) return header!;
              final poem = poems[header != null ? index - 1 : index];
              final firstLine = poem.body
                  .split('\n')
                  .map((line) => line.trim())
                  .firstWhere((line) => line.isNotEmpty, orElse: () => '');
              return Card(
                clipBehavior: Clip.antiAlias,
                child: ListTile(
                  minVerticalPadding: 12,
                  title: Text(
                    poem.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: firstLine.isEmpty
                      ? null
                      : Text(
                          firstLine,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: scheme.onSurfaceVariant),
                        ),
                  trailing: Icon(
                    Icons.chevron_right,
                    color: scheme.onSurfaceVariant,
                  ),
                  onTap: () {
                    if (onPoemSelected != null) {
                      onPoemSelected!(poem.id, poem.poemKey, poem.language);
                    } else {
                      Navigator.of(context).push(
                        ReaderPage.route(
                          poemId: poem.id,
                          poemKey: poem.poemKey,
                          language: poem.language,
                        ),
                      );
                    }
                  },
                ),
              );
            },
          ),
        };
      },
    );
  }
}
