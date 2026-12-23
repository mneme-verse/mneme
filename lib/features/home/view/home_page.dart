import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/widgets/mneme_logo.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/author/cubit/author_cubit.dart';
import 'package:mneme/features/author/view/author_page.dart';
import 'package:mneme/features/home/bloc/home_cubit.dart';
import 'package:mneme/features/reader/view/reader_page.dart';
import 'package:mneme/features/recitation/view/recitation_page.dart';
import 'package:mneme/features/search/cubit/search_cubit.dart';
import 'package:mneme/features/search/view/search_page.dart';
import 'package:mneme/features/settings/view/settings_page.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/features/study/view/study_page.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';

/// Top-level adaptive shell following Material 3 guidelines (no 2-item
/// `NavigationBar`):
/// - Mobile (`< 840dp`): `SearchBar` + `ModalNavigationDrawer`, `TabBar`
///   (`Study` with due badge | `Library`), bottom-right Extended FAB `Recite`.
/// - Desktop/Web (`>= 840dp`): permanent `296dp` `NavigationDrawer` with
///   `MnemeLogo`, Extended FAB `Recite`, `Study`/`Library`, expandable
///   **Recent poems**, and `Settings`.
class HomePage extends StatelessWidget {
  const HomePage({
    required this.language,
    this.languages,
    this.speechModelId,
    this.onSpeechModelChanged,
    this.onToggleLanguage,
    super.key,
  });

  final String language;
  final List<String>? languages;
  final String? speechModelId;
  final void Function(String modelId)? onSpeechModelChanged;
  final Future<void> Function(String language, {required bool enabled})?
  onToggleLanguage;

  static Route<void> route({
    required String language,
    List<String>? languages,
    String? speechModelId,
    void Function(String modelId)? onSpeechModelChanged,
    Future<void> Function(String language, {required bool enabled})?
    onToggleLanguage,
  }) {
    return MaterialPageRoute<void>(
      builder: (_) => HomePage(
        language: language,
        languages: languages,
        speechModelId: speechModelId,
        onSpeechModelChanged: onSpeechModelChanged,
        onToggleLanguage: onToggleLanguage,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final activeLangs = (languages != null && languages!.isNotEmpty)
        ? languages!
        : <String>[language];
    return BlocProvider(
      create: (context) => HomeCubit(
        context.read<PoetryRepository>(),
        multiLanguage: activeLangs.length > 1,
        // ignore: discarded_futures -- fire and forget
      )..fetchAuthors(),
      child: HomeView(
        language: language,
        languages: activeLangs,
        speechModelId: speechModelId,
        onSpeechModelChanged: onSpeechModelChanged,
        onToggleLanguage: onToggleLanguage,
      ),
    );
  }
}

class HomeView extends StatefulWidget {
  const HomeView({
    required this.language,
    this.languages,
    this.speechModelId,
    this.onSpeechModelChanged,
    this.onToggleLanguage,
    super.key,
    this.scrollController,
  });

  final String language;
  final List<String>? languages;
  final String? speechModelId;
  final void Function(String modelId)? onSpeechModelChanged;
  final Future<void> Function(String language, {required bool enabled})?
  onToggleLanguage;
  final ScrollController? scrollController;

  @override
  State<HomeView> createState() => _HomeViewState();
}

class _HomeViewState extends State<HomeView>
    with SingleTickerProviderStateMixin {
  static const int _initialRecentCount = 4;

  final _scaffoldKey = GlobalKey<ScaffoldState>();
  late final ScrollController _scrollController;
  late final TabController _tabController;
  StudyCubit? _studyCubit;

  // Smart start defaults to Library (index 1) until due items are confirmed.
  int _destination = 1;
  int _dueCount = 0;
  List<RecentPoem> _recentPoems = const <RecentPoem>[];
  bool _showAllRecent = false;
  AuthorListItem? _selectedAuthor;
  bool _smartStartResolved = false;

  List<String> get _activeLanguages =>
      (widget.languages != null && widget.languages!.isNotEmpty)
      ? widget.languages!
      : <String>[widget.language];

  StudyRepository? _maybeReadStudy() {
    try {
      return context.read<StudyRepository>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  @override
  void initState() {
    super.initState();
    _scrollController = widget.scrollController ?? ScrollController();
    _scrollController.addListener(_onScroll);
    _tabController = TabController(length: 2, vsync: this, initialIndex: 1);
    _tabController.addListener(() {
      if (!_tabController.indexIsChanging &&
          _destination != _tabController.index) {
        setState(() => _destination = _tabController.index);
      }
    });
    final study = _maybeReadStudy();
    if (study != null) {
      _studyCubit = StudyCubit(
        study,
        context.read<PoetryRepository>(),
        activeLanguages: _activeLanguages,
      );
      unawaited(_refreshStudyAndRecent());
    }
  }

  @override
  void didUpdateWidget(HomeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.languages != widget.languages ||
        oldWidget.language != widget.language) {
      unawaited(context.read<HomeCubit>().fetchAuthors());
      unawaited(_refreshStudyAndRecent());
    }
  }

  @override
  void dispose() {
    if (widget.scrollController == null) {
      _scrollController.dispose();
    }
    _tabController.dispose();
    unawaited(_studyCubit?.close() ?? Future<void>.value());
    super.dispose();
  }

  Future<void> _refreshStudyAndRecent() async {
    final study = _maybeReadStudy();
    if (study == null) return;
    final langs = _activeLanguages;
    final recents = await study.recentPoems(activeLanguages: langs);
    final cubit = _studyCubit;
    if (cubit != null) {
      await cubit.load(languages: langs);
    }
    if (!mounted) return;
    final due = switch (cubit?.state) {
      StudyLoaded(:final totalDueCount) => totalDueCount,
      _ => 0,
    };
    setState(() {
      _recentPoems = recents;
      _dueCount = due;
      if (!_smartStartResolved) {
        _smartStartResolved = true;
        if (due > 0) {
          _destination = 0;
          _tabController.index = 0;
        }
      }
    });
  }

  void _setDestination(int index) {
    setState(() => _destination = index);
    if (_tabController.index != index) {
      _tabController.animateTo(index);
    }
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

  void _openSearch() {
    final scope = _destination == 0 ? SearchScope.study : SearchScope.library;
    unawaited(
      Navigator.of(context)
          .push(
            SearchPage.route(
              activeLanguages: _activeLanguages,
              initialScope: scope,
            ),
          )
          .then((_) {
            if (mounted) unawaited(_refreshStudyAndRecent());
          }),
    );
  }

  void _openRecite() {
    unawaited(
      Navigator.of(context)
          .push(
            RecitationPage.route(
              language: _activeLanguages.first,
              availableLanguages: _activeLanguages,
              modelId: widget.speechModelId,
            ),
          )
          .then((_) {
            if (mounted) unawaited(_refreshStudyAndRecent());
          }),
    );
  }

  void _openSettings() {
    unawaited(
      Navigator.of(context)
          .push(
            SettingsPage.route(
              language: widget.language,
              languages: _activeLanguages,
              initialModelId: widget.speechModelId,
              onModelChanged: widget.onSpeechModelChanged,
              onToggleLanguage: widget.onToggleLanguage,
            ),
          )
          .then((_) {
            if (mounted) unawaited(_refreshStudyAndRecent());
          }),
    );
  }

  void _openRecentPoem(RecentPoem poem) {
    unawaited(
      Navigator.of(context)
          .push(
            ReaderPage.route(
              poemId: poem.poemId,
              poemKey: poem.poemKey,
              language: poem.language,
            ),
          )
          .then((_) {
            if (mounted) unawaited(_refreshStudyAndRecent());
          }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return LayoutBuilder(
      builder: (context, constraints) {
        final isDesktop = constraints.maxWidth >= 840;
        final studyBody = _buildStudyPane();
        final libraryBody = _buildLibraryPane(isDesktop: isDesktop);

        final body = _destination == 0 ? studyBody : libraryBody;

        if (isDesktop) {
          return Scaffold(
            body: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: 296,
                  child: _DrawerPanel(
                    destination: _destination,
                    dueCount: _dueCount,
                    recentPoems: _recentPoems,
                    showAllRecent: _showAllRecent,
                    onSelectDestination: _setDestination,
                    onRecite: _openRecite,
                    onOpenRecent: _openRecentPoem,
                    onToggleShowAllRecent: () =>
                        setState(() => _showAllRecent = !_showAllRecent),
                    onOpenSettings: _openSettings,
                  ),
                ),
                VerticalDivider(width: 1, color: scheme.outlineVariant),
                Expanded(
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 14, 20, 10),
                        child: Row(
                          children: [
                            Expanded(
                              child: _SearchBarTrigger(
                                hint: _destination == 0
                                    ? l10n.searchInStudyHint
                                    : l10n.searchAllLibraryHint,
                                onTap: _openSearch,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Expanded(child: body),
                    ],
                  ),
                ),
              ],
            ),
          );
        }

        return Scaffold(
          key: _scaffoldKey,
          drawer: Drawer(
            width: 296,
            child: SafeArea(
              child: _DrawerPanel(
                destination: _destination,
                dueCount: _dueCount,
                recentPoems: _recentPoems,
                showAllRecent: _showAllRecent,
                onSelectDestination: (index) {
                  Navigator.of(context).pop();
                  _setDestination(index);
                },
                onRecite: () {
                  Navigator.of(context).pop();
                  _openRecite();
                },
                onOpenRecent: (poem) {
                  Navigator.of(context).pop();
                  _openRecentPoem(poem);
                },
                onToggleShowAllRecent: () =>
                    setState(() => _showAllRecent = !_showAllRecent),
                onOpenSettings: () {
                  Navigator.of(context).pop();
                  _openSettings();
                },
              ),
            ),
          ),
          body: SafeArea(
            bottom: false,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
                  child: _SearchBarTrigger(
                    leading: IconButton(
                      tooltip: l10n.openMenu,
                      icon: const Icon(Icons.menu),
                      onPressed: () => _scaffoldKey.currentState?.openDrawer(),
                    ),
                    hint: _destination == 0
                        ? l10n.searchInStudyHint
                        : l10n.searchAllLibraryHint,
                    onTap: _openSearch,
                  ),
                ),
                TabBar(
                  controller: _tabController,
                  tabs: [
                    Tab(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(l10n.navStudy),
                          if (_dueCount > 0) ...[
                            const SizedBox(width: 6),
                            Badge(label: Text('$_dueCount')),
                          ],
                        ],
                      ),
                    ),
                    Tab(text: l10n.navLibrary),
                  ],
                ),
                Expanded(
                  child: TabBarView(
                    controller: _tabController,
                    children: [studyBody, libraryBody],
                  ),
                ),
              ],
            ),
          ),
          floatingActionButton: FloatingActionButton.extended(
            onPressed: _openRecite,
            icon: const Icon(Icons.mic),
            label: Text(l10n.recite),
          ),
        );
      },
    );
  }

  Widget _buildStudyPane() {
    final cubit = _studyCubit;
    if (cubit == null) {
      return Center(child: Text(context.l10n.nothingDue));
    }
    return BlocProvider.value(
      value: cubit,
      child: StudyView(
        embedded: true,
        speechModelId: widget.speechModelId,
        onOpenSettings: _openSettings,
        onDueCountChanged: (count) {
          if (mounted && _dueCount != count) {
            setState(() => _dueCount = count);
          }
        },
      ),
    );
  }

  Widget _buildLibraryPane({required bool isDesktop}) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final langs = _activeLanguages;

    return BlocBuilder<HomeCubit, HomeState>(
      builder: (context, state) {
        if (state is HomeLoading) {
          return const Center(child: CircularProgressIndicator());
        } else if (state is HomeError) {
          return Center(child: Text('Error: ${state.message}'));
        } else if (state is HomeLoaded) {
          final items = state.authorItems;
          final effectiveSelected =
              (_selectedAuthor != null &&
                  items.any(
                    (i) =>
                        i.author.name == _selectedAuthor!.author.name &&
                        i.language == _selectedAuthor!.language,
                  ))
              ? _selectedAuthor
              : (items.isNotEmpty ? items.first : null);

          final authorColumn = Column(
            children: [
              if (langs.length > 1)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        ChoiceChip(
                          label: Text(l10n.allLanguages),
                          selected: state.languageFilter == null,
                          onSelected: (_) => unawaited(
                            context.read<HomeCubit>().setLanguageFilter(null),
                          ),
                        ),
                        for (final lang in langs) ...[
                          const SizedBox(width: 8),
                          ChoiceChip(
                            label: Text(
                              lang == 'ru'
                                  ? l10n.languageRussian
                                  : l10n.languageEnglish,
                            ),
                            selected: state.languageFilter == lang,
                            onSelected: (_) => unawaited(
                              context.read<HomeCubit>().setLanguageFilter(lang),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              Expanded(
                child: items.isEmpty
                    ? Center(child: Text(l10n.noAuthorsFound))
                    : ListView.builder(
                        controller: _scrollController,
                        padding: const EdgeInsets.fromLTRB(12, 8, 12, 92),
                        itemCount: state.hasReachedMax
                            ? items.length
                            : items.length + 1,
                        itemBuilder: (context, index) {
                          if (index >= items.length) {
                            return const Center(
                              child: Padding(
                                padding: EdgeInsets.all(8),
                                child: CircularProgressIndicator(),
                              ),
                            );
                          }
                          final item = items[index];
                          final author = item.author;
                          final isSelected =
                              isDesktop &&
                              effectiveSelected?.author.name == author.name &&
                              effectiveSelected?.language == item.language;
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: ListTile(
                              selected: isSelected,
                              selectedTileColor: scheme.secondaryContainer
                                  .withValues(alpha: 0.55),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                              leading: CircleAvatar(
                                backgroundColor: scheme.primaryContainer,
                                foregroundColor: scheme.onPrimaryContainer,
                                child: Text(_monogram(author.name)),
                              ),
                              title: Text(
                                author.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                l10n.poemsCount(author.poemCount),
                              ),
                              trailing:
                                  langs.length > 1 && item.language.isNotEmpty
                                  ? Text(
                                      item.language.toUpperCase(),
                                      style: theme.textTheme.labelSmall
                                          ?.copyWith(
                                            color: scheme.onSurfaceVariant,
                                          ),
                                    )
                                  : null,
                              onTap: () {
                                if (isDesktop) {
                                  setState(() => _selectedAuthor = item);
                                } else {
                                  unawaited(
                                    Navigator.of(context)
                                        .push(
                                          AuthorPage.route(
                                            authorName: author.name,
                                            language: item.language,
                                          ),
                                        )
                                        .then((_) {
                                          if (mounted) {
                                            unawaited(_refreshStudyAndRecent());
                                          }
                                        }),
                                  );
                                }
                              },
                            ),
                          );
                        },
                      ),
              ),
            ],
          );

          if (!isDesktop) return authorColumn;

          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(width: 340, child: authorColumn),
              VerticalDivider(width: 1, color: scheme.outlineVariant),
              Expanded(
                child: effectiveSelected == null
                    ? Center(
                        child: Text(
                          l10n.noAuthorsFound,
                          style: theme.textTheme.bodyLarge?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      )
                    : _DesktopAuthorDetail(
                        key: ValueKey(
                          'desktop-author-${effectiveSelected.language}-'
                          '${effectiveSelected.author.name}',
                        ),
                        authorName: effectiveSelected.author.name,
                        poemCount: effectiveSelected.author.poemCount,
                        onPoemOpened: () => unawaited(_refreshStudyAndRecent()),
                      ),
              ),
            ],
          );
        }
        return const SizedBox.shrink();
      },
    );
  }

  static String _monogram(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return '?';
    final parts = trimmed.split(RegExp(r'\s+'));
    if (parts.length == 1) {
      return parts.first.characters.take(2).toString().toUpperCase();
    }
    return '${parts.first.characters.first}${parts.last.characters.first}'
        .toUpperCase();
  }
}

class _DesktopAuthorDetail extends StatelessWidget {
  const _DesktopAuthorDetail({
    required this.authorName,
    required this.poemCount,
    required this.onPoemOpened,
    super.key,
  });

  final String authorName;
  final int poemCount;
  final VoidCallback onPoemOpened;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return BlocProvider(
      create: (context) => AuthorCubit(context.read<PoetryRepository>())
        // ignore: discarded_futures -- fire and forget
        ..load(authorName),
      child: AuthorPoemsBody(
        authorName: authorName,
        header: Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                authorName,
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                l10n.poemsCount(poemCount),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        onPoemSelected: (poemId, poemKey, language) {
          unawaited(
            Navigator.of(context)
                .push(
                  ReaderPage.route(
                    poemId: poemId,
                    poemKey: poemKey,
                    language: language,
                  ),
                )
                .then((_) => onPoemOpened()),
          );
        },
      ),
    );
  }
}

class _SearchBarTrigger extends StatelessWidget {
  const _SearchBarTrigger({
    required this.hint,
    required this.onTap,
    this.leading,
  });

  final String hint;
  final VoidCallback onTap;
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Semantics(
      button: true,
      label: hint,
      child: Material(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(28),
        child: InkWell(
          key: const ValueKey('home-search-trigger'),
          borderRadius: BorderRadius.circular(28),
          onTap: onTap,
          child: SizedBox(
            height: 52,
            child: Row(
              children: [
                if (leading != null)
                  leading!
                else
                  Padding(
                    padding: const EdgeInsets.only(left: 16, right: 12),
                    child: Icon(Icons.search, color: scheme.onSurfaceVariant),
                  ),
                Expanded(
                  child: Text(
                    hint,
                    style: theme.textTheme.bodyLarge?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 16),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DrawerPanel extends StatelessWidget {
  const _DrawerPanel({
    required this.destination,
    required this.dueCount,
    required this.recentPoems,
    required this.showAllRecent,
    required this.onSelectDestination,
    required this.onRecite,
    required this.onOpenRecent,
    required this.onToggleShowAllRecent,
    required this.onOpenSettings,
  });

  final int destination;
  final int dueCount;
  final List<RecentPoem> recentPoems;
  final bool showAllRecent;
  final ValueChanged<int> onSelectDestination;
  final VoidCallback onRecite;
  final ValueChanged<RecentPoem> onOpenRecent;
  final VoidCallback onToggleShowAllRecent;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final visibleRecents = showAllRecent
        ? recentPoems
        : recentPoems.take(_HomeViewState._initialRecentCount).toList();

    return Material(
      color: scheme.surfaceContainerLow,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 14),
            child: Row(
              children: [
                const MnemeLogo(size: 36),
                const SizedBox(width: 12),
                Text(
                  l10n.appTitle,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: FloatingActionButton.extended(
                heroTag: 'drawer-recite-fab',
                elevation: 0,
                onPressed: onRecite,
                icon: const Icon(Icons.mic),
                label: Text(l10n.recite),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Column(
              children: [
                _NavItem(
                  key: const ValueKey('nav-study'),
                  icon: Icons.school_outlined,
                  selectedIcon: Icons.school,
                  label: l10n.navStudy,
                  selected: destination == 0,
                  trailing: dueCount > 0
                      ? Badge(label: Text('$dueCount'))
                      : null,
                  onTap: () => onSelectDestination(0),
                ),
                const SizedBox(height: 4),
                _NavItem(
                  key: const ValueKey('nav-library'),
                  icon: Icons.menu_book_outlined,
                  selectedIcon: Icons.menu_book,
                  label: l10n.navLibrary,
                  selected: destination == 1,
                  onTap: () => onSelectDestination(1),
                ),
              ],
            ),
          ),
          if (recentPoems.isNotEmpty) ...[
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 20, vertical: 10),
              child: Divider(height: 1),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 6),
              child: Text(
                l10n.recentPoems,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                children: [
                  for (final poem in visibleRecents)
                    ListTile(
                      dense: true,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      leading: Icon(
                        Icons.history,
                        size: 18,
                        color: scheme.onSurfaceVariant,
                      ),
                      title: Text(
                        poem.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        poem.authorNames,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () => onOpenRecent(poem),
                    ),
                  if (recentPoems.length > _HomeViewState._initialRecentCount)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        key: const ValueKey('recent-poems-toggle'),
                        onPressed: onToggleShowAllRecent,
                        child: Text(
                          showAllRecent
                              ? l10n.showLess
                              : l10n.showAllCount(recentPoems.length),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ] else
            const Spacer(),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 20),
            child: Divider(height: 1),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
            child: _NavItem(
              key: const ValueKey('home-settings-button'),
              icon: Icons.settings_outlined,
              selectedIcon: Icons.settings,
              label: l10n.settings,
              selected: false,
              onTap: onOpenSettings,
            ),
          ),
        ],
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.icon,
    required this.selectedIcon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.trailing,
    super.key,
  });

  final IconData icon;
  final IconData selectedIcon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected ? scheme.secondaryContainer : Colors.transparent,
        borderRadius: BorderRadius.circular(24),
        child: InkWell(
          borderRadius: BorderRadius.circular(24),
          onTap: onTap,
          child: SizedBox(
            height: 48,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  Icon(
                    selected ? selectedIcon : icon,
                    color: selected
                        ? scheme.onSecondaryContainer
                        : scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      label,
                      style: Theme.of(context).textTheme.labelLarge?.copyWith(
                        color: selected
                            ? scheme.onSecondaryContainer
                            : scheme.onSurface,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  ?trailing,
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
