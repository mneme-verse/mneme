import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/features/author/view/author_page.dart';
import 'package:mneme/features/home/bloc/home_cubit.dart';
import 'package:mneme/features/recitation/view/recitation_page.dart';
import 'package:mneme/features/search/view/search_page.dart';
import 'package:mneme/features/settings/view/settings_page.dart';
import 'package:mneme/features/study/view/study_page.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/repository/poetry_repository.dart';

class HomePage extends StatelessWidget {
  const HomePage({
    required this.language,
    this.speechModelId,
    this.onSpeechModelChanged,
    super.key,
  });

  /// Active corpus language, constraining search.
  final String language;

  /// Speech model identifier override, or null to resolve from [language].
  final String? speechModelId;

  /// Called when the user switches the speech recognition model in settings.
  final void Function(String modelId)? onSpeechModelChanged;

  static Route<void> route({
    required String language,
    String? speechModelId,
    void Function(String modelId)? onSpeechModelChanged,
  }) {
    return MaterialPageRoute<void>(
      builder: (_) => HomePage(
        language: language,
        speechModelId: speechModelId,
        onSpeechModelChanged: onSpeechModelChanged,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (context) => HomeCubit(
        context.read<PoetryRepository>(),
        // ignore: discarded_futures -- fire and forget
      )..fetchAuthors(),
      child: HomeView(
        language: language,
        speechModelId: speechModelId,
        onSpeechModelChanged: onSpeechModelChanged,
      ),
    );
  }
}

class HomeView extends StatefulWidget {
  const HomeView({
    required this.language,
    this.speechModelId,
    this.onSpeechModelChanged,
    super.key,
    this.scrollController,
  });

  /// Active corpus language, constraining search.
  final String language;

  /// Speech model identifier override, or null to resolve from [language].
  final String? speechModelId;

  /// Called when the user switches the speech recognition model in settings.
  final void Function(String modelId)? onSpeechModelChanged;

  /// Optional scroll controller for testing purposes.
  final ScrollController? scrollController;

  @override
  State<HomeView> createState() => _HomeViewState();
}

class _HomeViewState extends State<HomeView> {
  late final ScrollController _scrollController;

  @override
  void initState() {
    super.initState();
    _scrollController = widget.scrollController ?? ScrollController();
    _scrollController.addListener(_onScroll);
  }

  @override
  void dispose() {
    if (widget.scrollController == null) {
      _scrollController.dispose();
    }
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final maxScroll = _scrollController.position.maxScrollExtent;
    final currentScroll = _scrollController.offset;
    if (currentScroll >= maxScroll) {
      final cubit = context.read<HomeCubit>();
      final state = cubit.state;
      if (state is HomeLoaded && !state.hasReachedMax) {
        // ignore: discarded_futures -- fire and forget
        cubit.fetchAuthors(offset: state.authors.length);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(context.l10n.authors),
        actions: [
          IconButton(
            tooltip: context.l10n.search,
            icon: const Icon(Icons.search),
            onPressed: () => Navigator.of(context).push(
              SearchPage.route(activeLanguages: [widget.language]),
            ),
          ),
          IconButton(
            tooltip: context.l10n.review,
            icon: const Icon(Icons.school),
            onPressed: () => Navigator.of(context).push(
              StudyPage.route(speechModelId: widget.speechModelId),
            ),
          ),
          IconButton(
            tooltip: context.l10n.recite,
            icon: const Icon(Icons.mic),
            onPressed: () => Navigator.of(context).push(
              RecitationPage.route(
                language: widget.language,
                modelId: widget.speechModelId,
              ),
            ),
          ),
          IconButton(
            key: const ValueKey('home-settings-button'),
            tooltip: context.l10n.settings,
            icon: const Icon(Icons.settings),
            onPressed: () => Navigator.of(context).push(
              SettingsPage.route(
                language: widget.language,
                initialModelId: widget.speechModelId,
                onModelChanged: widget.onSpeechModelChanged,
              ),
            ),
          ),
        ],
      ),
      body: BlocBuilder<HomeCubit, HomeState>(
        builder: (context, state) {
          if (state is HomeLoading) {
            return const Center(child: CircularProgressIndicator());
          } else if (state is HomeError) {
            return Center(child: Text('Error: ${state.message}'));
          } else if (state is HomeLoaded) {
            if (state.authors.isEmpty) {
              return Center(child: Text(context.l10n.noAuthorsFound));
            }
            return ListView.builder(
              controller: _scrollController,
              itemCount: state.hasReachedMax
                  ? state.authors.length
                  : state.authors.length + 1,
              itemBuilder: (context, index) {
                if (index >= state.authors.length) {
                  return const Center(
                    child: Padding(
                      padding: EdgeInsets.all(8),
                      child: CircularProgressIndicator(),
                    ),
                  );
                }
                final author = state.authors[index];
                return ListTile(
                  title: Text(author.name),
                  subtitle: Text(context.l10n.poemsCount(author.poemCount)),
                  onTap: () => Navigator.of(context).push(
                    AuthorPage.route(authorName: author.name),
                  ),
                );
              },
            );
          }
          return const SizedBox.shrink();
        },
      ),
    );
  }
}
