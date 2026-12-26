import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/app/web_session_controller.dart';
import 'package:mneme/app/web_session_state.dart';
import 'package:mneme/app/widgets/author_links.dart';
import 'package:mneme/app/widgets/fsrs_grade_bar.dart';
import 'package:mneme/app/widgets/theme_style_picker.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/features/author/view/author_page.dart';
import 'package:mneme/features/import/user_poem_utils.dart';
import 'package:mneme/features/import/view/import_poem_page.dart';
import 'package:mneme/features/reader/cubit/reader_cubit.dart';
import 'package:mneme/features/recitation/cubit/recitation_cubit.dart';
import 'package:mneme/features/recitation/view/recitation_page.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/features/study/view/chunk_review_page.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/external_url_launcher.dart';
import 'package:mneme/resources/poem_attribution.dart';

/// Distraction-free poem reader. Centered serif reading column with clean
/// action row (`Recite` + `Add to study` or `Practice` + `In study` badge),
/// overflow menu (`Edit` / `Delete` for custom works and `Remove from study`),
/// and pinned `FsrsGradeBar` when embedded or opened in review mode.
class ReaderPage extends StatefulWidget {
  const ReaderPage({
    required this.poemId,
    this.poemKey,
    this.language,
    this.reviewMode = false,
    this.onAuthorTap,
    this.onStudyChanged,
    this.onPoemChanged,
    this.onPoemDeleted,
    super.key,
  });

  final int poemId;
  final String? poemKey;
  final String? language;
  final bool reviewMode;
  final ValueChanged<String>? onAuthorTap;
  final VoidCallback? onStudyChanged;
  final VoidCallback? onPoemChanged;
  final VoidCallback? onPoemDeleted;

  static Route<bool> route({
    required int poemId,
    String? poemKey,
    String? language,
    bool reviewMode = false,
    ValueChanged<String>? onAuthorTap,
    VoidCallback? onStudyChanged,
    VoidCallback? onPoemChanged,
    VoidCallback? onPoemDeleted,
  }) {
    return MaterialPageRoute<bool>(
      builder: (_) => ReaderPage(
        poemId: poemId,
        poemKey: poemKey,
        language: language,
        reviewMode: reviewMode,
        onAuthorTap: onAuthorTap,
        onStudyChanged: onStudyChanged,
        onPoemChanged: onPoemChanged,
        onPoemDeleted: onPoemDeleted,
      ),
    );
  }

  @override
  State<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends State<ReaderPage> {
  WebSessionController? _webSession;
  Object? _routeToken;

  SavedReaderRoute get _savedRoute => SavedReaderRoute(
    poemId: widget.poemId,
    poemKey: widget.poemKey,
    language: widget.language,
    reviewMode: widget.reviewMode,
  );

  @override
  void initState() {
    super.initState();
    _webSession = maybeReadWebSession(context);
    _routeToken = _webSession?.registerRoute(_savedRoute);
  }

  @override
  void dispose() {
    final token = _routeToken;
    if (token != null) {
      _webSession?.unregisterRoute(token);
    }
    super.dispose();
  }

  StudyRepository? _maybeReadStudy(BuildContext context) {
    try {
      return context.read<StudyRepository>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (context) =>
          ReaderCubit(
            context.read<PoetryRepository>(),
            widget.reviewMode
                ? context.read<StudyRepository>()
                : _maybeReadStudy(context),
            // ignore: discarded_futures -- fire and forget
          )..load(
            widget.poemId,
            language: widget.language,
            poemKey: widget.poemKey,
          ),
      child: ReaderView(
        reviewMode: widget.reviewMode,
        onAuthorTap: widget.onAuthorTap,
        onStudyChanged: widget.onStudyChanged,
        onPoemChanged: widget.onPoemChanged,
        onPoemDeleted: widget.onPoemDeleted,
      ),
    );
  }
}

/// Reader body; separated for testability and Desktop embedded review.
class ReaderView extends StatefulWidget {
  const ReaderView({
    required this.reviewMode,
    this.embedded = false,
    this.onReviewCompleted,
    this.onAuthorTap,
    this.onStudyChanged,
    this.onPoemChanged,
    this.onPoemDeleted,
    super.key,
  });

  final bool reviewMode;
  final bool embedded;
  final VoidCallback? onReviewCompleted;
  final ValueChanged<String>? onAuthorTap;
  final VoidCallback? onStudyChanged;
  final VoidCallback? onPoemChanged;
  final VoidCallback? onPoemDeleted;

  @override
  State<ReaderView> createState() => _ReaderViewState();
}

class _ReaderViewState extends State<ReaderView> {
  final ScrollController _scrollController = ScrollController();
  AppPreferencesCubit? _prefsCubit;
  String? _activePoemKey;
  String? _restoredPoemKey;
  double _currentScrollOffset = 0;
  double _lastSavedOffset = 0;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_handleScrollOffset);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _prefsCubit = _maybeReadPrefs(context);
  }

  void _handleScrollOffset() {
    if (_scrollController.hasClients) {
      _currentScrollOffset = _scrollController.offset;
    }
  }

  bool get reviewMode => widget.reviewMode;
  bool get embedded => widget.embedded;
  VoidCallback? get onReviewCompleted => widget.onReviewCompleted;
  ValueChanged<String>? get onAuthorTap => widget.onAuthorTap;
  VoidCallback? get onStudyChanged => widget.onStudyChanged;
  VoidCallback? get onPoemChanged => widget.onPoemChanged;
  VoidCallback? get onPoemDeleted => widget.onPoemDeleted;

  AppPreferencesCubit? _maybeReadPrefs(BuildContext context) {
    try {
      return context.read<AppPreferencesCubit>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  void _saveOffsetIfChanged(String? poemKey, double offset) {
    if (poemKey == null || poemKey.isEmpty) return;
    if ((offset - _lastSavedOffset).abs() < 4) return;
    _lastSavedOffset = offset;
    unawaited(_prefsCubit?.saveReaderScrollOffset(poemKey, offset));
  }

  void _maybeRestoreScrollOffset(String poemKey) {
    if (_restoredPoemKey == poemKey) return;
    _activePoemKey = poemKey;
    _restoredPoemKey = poemKey;
    final saved = _prefsCubit?.getReaderScrollOffset(poemKey) ?? 0;
    _currentScrollOffset = saved;
    _lastSavedOffset = saved;
    if (saved <= 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final target = saved.clamp(
        0.0,
        _scrollController.position.maxScrollExtent,
      );
      if (target > 0) {
        _scrollController.jumpTo(target);
      }
    });
  }

  @override
  void dispose() {
    final key = _activePoemKey;
    if (key != null && (_currentScrollOffset - _lastSavedOffset).abs() >= 4) {
      unawaited(
        _prefsCubit?.saveReaderScrollOffset(key, _currentScrollOffset),
      );
    }
    _scrollController
      ..removeListener(_handleScrollOffset)
      ..dispose();
    super.dispose();
  }

  Future<void> _showTypographySheet(BuildContext context) async {
    final prefsCubit = _maybeReadPrefs(context);
    if (prefsCubit == null) return;
    final l10n = context.l10n;
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) => BlocProvider.value(
        value: prefsCubit,
        child: BlocBuilder<AppPreferencesCubit, AppPreferencesState>(
          builder: (ctx, prefsState) {
            final theme = Theme.of(ctx);
            final scheme = theme.colorScheme;
            return SingleChildScrollView(
              key: const ValueKey('reader-typography-sheet'),
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    l10n.readingAppearance,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          l10n.readingFontSize,
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      Text(
                        '${prefsState.poemFontSize.round()} pt',
                        style: theme.textTheme.labelLarge,
                      ),
                    ],
                  ),
                  Slider(
                    key: const ValueKey('reader-font-size-slider'),
                    min: MnemeTypography.minPoemFontSize,
                    max: MnemeTypography.maxPoemFontSize,
                    divisions:
                        (MnemeTypography.maxPoemFontSize -
                                MnemeTypography.minPoemFontSize)
                            .round(),
                    value: prefsState.poemFontSize,
                    onChanged: (value) =>
                        unawaited(prefsCubit.setPoemFontSize(value)),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    l10n.appearance,
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SegmentedButton<ThemeMode>(
                    key: const ValueKey('reader-theme-mode'),
                    segments: [
                      ButtonSegment<ThemeMode>(
                        value: ThemeMode.system,
                        label: Text(l10n.themeSystem),
                      ),
                      ButtonSegment<ThemeMode>(
                        value: ThemeMode.light,
                        label: Text(l10n.themeLight),
                      ),
                      ButtonSegment<ThemeMode>(
                        value: ThemeMode.dark,
                        label: Text(l10n.themeDark),
                      ),
                    ],
                    selected: {prefsState.themeMode},
                    onSelectionChanged: (selection) =>
                        unawaited(prefsCubit.setThemeMode(selection.first)),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    l10n.themeStyle,
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 8),
                  ThemeStylePicker(
                    selected: prefsState.themeStyle,
                    onChanged: (style) =>
                        unawaited(prefsCubit.setThemeStyle(style)),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final hasStudy = _maybeReadStudy(context) != null;
    final hasPrefs = _maybeReadPrefs(context) != null;
    return BlocBuilder<ReaderCubit, ReaderState>(
      builder: (context, state) {
        final loaded = state is ReaderLoaded ? state : null;
        if (loaded != null) {
          _maybeRestoreScrollOffset(loaded.poem.poemKey);
        }
        final isCustom = loaded != null && isUserPoemKey(loaded.poem.poemKey);
        final body = NotificationListener<ScrollEndNotification>(
          onNotification: (notification) {
            _saveOffsetIfChanged(_activePoemKey, notification.metrics.pixels);
            return false;
          },
          child: _ReaderBody(
            state: state,
            reviewMode: reviewMode,
            scrollController: _scrollController,
            onAddToStudy: () => _addToStudy(context),
            onPractice: loaded == null
                ? null
                : () => _practice(context, loaded),
            onRecite: loaded == null ? null : () => _recite(context, loaded),
            onAuthorTap: onAuthorTap,
          ),
        );

        final intervalLabels =
            (loaded != null && loaded.reviewIntervals.isNotEmpty)
            ? <fsrs.Rating, String>{
                for (final entry in loaded.reviewIntervals.entries)
                  entry.key: formatFsrsInterval(l10n, entry.value),
              }
            : null;
        final bottomBar = (loaded != null && reviewMode)
            ? FsrsGradeBar(
                intervalLabels: intervalLabels,
                onGrade: _grade(context),
              )
            : null;

        final showOverflow =
            loaded != null && (loaded.isInStudy || isCustom || hasStudy);
        final typographyButton = hasPrefs
            ? IconButton(
                key: const ValueKey('reader-typography-button'),
                tooltip: l10n.readingAppearance,
                icon: const Icon(Icons.text_fields),
                onPressed: () => unawaited(_showTypographySheet(context)),
              )
            : null;
        if (embedded) {
          return Column(
            children: [
              if (showOverflow || typographyButton != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 12, 0),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      ?typographyButton,
                      if (showOverflow)
                        _buildOverflowMenu(
                          context,
                          loaded,
                          hasStudy: hasStudy,
                        ),
                    ],
                  ),
                ),
              Expanded(child: body),
              ?bottomBar,
            ],
          );
        }

        return Scaffold(
          appBar: AppBar(
            actions: [
              ?typographyButton,
              if (showOverflow)
                _buildOverflowMenu(context, loaded, hasStudy: hasStudy),
            ],
          ),
          body: body,
          bottomNavigationBar: bottomBar,
        );
      },
    );
  }

  StudyRepository? _maybeReadStudy(BuildContext context) {
    try {
      return context.read<StudyRepository>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  Widget _buildOverflowMenu(
    BuildContext context,
    ReaderLoaded loaded, {
    required bool hasStudy,
  }) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final isCustom = isUserPoemKey(loaded.poem.poemKey);
    return PopupMenuButton<String>(
      key: const ValueKey('reader-overflow-menu'),
      tooltip: l10n.moreOptions,
      onSelected: (value) {
        if (value == 'edit') {
          _editCustomPoem(context, loaded).ignore();
        } else if (value == 'revert') {
          _confirmRevertCorpusPoem(context, loaded).ignore();
        } else if (value == 'delete') {
          _confirmDeleteCustomPoem(context, loaded).ignore();
        } else if (value == 'remove') {
          _confirmRemoveFromStudy(context).ignore();
        }
      },
      itemBuilder: (context) => [
        if (isCustom || hasStudy)
          PopupMenuItem<String>(
            key: const ValueKey('reader-menu-edit'),
            value: 'edit',
            child: Row(
              children: [
                const Icon(Icons.edit_outlined),
                const SizedBox(width: 12),
                Flexible(child: Text(l10n.editWork)),
              ],
            ),
          ),
        if (loaded.isEditedCorpus && hasStudy)
          PopupMenuItem<String>(
            key: const ValueKey('reader-menu-revert'),
            value: 'revert',
            child: Row(
              children: [
                const Icon(Icons.restore),
                const SizedBox(width: 12),
                Flexible(child: Text(l10n.revertToOriginal)),
              ],
            ),
          ),
        if (loaded.isInStudy)
          PopupMenuItem<String>(
            key: const ValueKey('reader-menu-remove-study'),
            value: 'remove',
            child: Row(
              children: [
                Icon(Icons.bookmark_remove_outlined, color: scheme.error),
                const SizedBox(width: 12),
                Flexible(child: Text(l10n.removeFromStudy)),
              ],
            ),
          ),
        if (isCustom)
          PopupMenuItem<String>(
            key: const ValueKey('reader-menu-delete'),
            value: 'delete',
            child: Row(
              children: [
                Icon(Icons.delete_outline, color: scheme.error),
                const SizedBox(width: 12),
                Flexible(child: Text(l10n.deleteWork)),
              ],
            ),
          ),
      ],
    );
  }

  Future<void> _editCustomPoem(
    BuildContext context,
    ReaderLoaded loaded,
  ) async {
    final result = await Navigator.of(context)
        .push(ImportPoemPage.route(editingPoem: loaded.poem));
    if (!context.mounted || result == null) return;
    final poem = result.poem;
    await context.read<ReaderCubit>().load(
      poem.id,
      poemKey: poem.poemKey,
      language: poem.language,
    );
    if (!context.mounted) return;
    onPoemChanged?.call();
    onStudyChanged?.call();
  }

  Future<void> _confirmRevertCorpusPoem(
    BuildContext context,
    ReaderLoaded loaded,
  ) async {
    final study = _maybeReadStudy(context);
    if (study == null) return;
    final poetry = context.read<PoetryRepository>();
    final original = await poetry.getOriginalCorpusPoemByKey(
      loaded.poem.poemKey,
      language: loaded.poem.language,
    );
    if (!context.mounted || original == null) return;
    final impact = loaded.isInStudy
        ? await study.previewUserPoemEditImpact(
            poemKey: loaded.poem.poemKey,
            oldBody: loaded.poem.body,
            newBody: original.body,
          )
        : null;
    if (!context.mounted) return;
    final l10n = context.l10n;
    final bodyText = (impact != null && impact.resetStudiedChunks > 0)
        ? l10n.revertProgressWarningBody(
            impact.resetStudiedChunks,
            impact.preservedChunks,
          )
        : l10n.revertWorkBody;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.revertWorkTitle),
        content: Text(bodyText),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: const ValueKey('reader-confirm-revert'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.revertToOriginal),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    await study.revertCorpusPoemOverride(
      poemKey: loaded.poem.poemKey,
      originalBody: original.body,
      originalTitle: original.title,
      originalAuthorNames: original.authorNames,
      originalLanguage: original.language,
    );
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(l10n.workReverted)));
    await context.read<ReaderCubit>().load(
      original.id,
      poemKey: original.poemKey,
      language: original.language,
    );
    if (!context.mounted) return;
    onPoemChanged?.call();
    onStudyChanged?.call();
  }

  Future<void> _confirmDeleteCustomPoem(
    BuildContext context,
    ReaderLoaded loaded,
  ) async {
    final study = _maybeReadStudy(context);
    if (study == null) return;

    final l10n = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.deleteWorkTitle),
        content: Text(l10n.deleteWorkBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: const ValueKey('reader-confirm-delete'),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogContext).colorScheme.error,
              foregroundColor: Theme.of(dialogContext).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.deleteWork),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    await study.deleteUserPoem(loaded.poem.poemKey);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(l10n.workDeleted)));
    onPoemDeleted?.call();
    onStudyChanged?.call();
    if (!embedded) {
      Navigator.of(context).pop(true);
    }
  }

  Future<void> _recite(BuildContext context, ReaderLoaded loaded) async {
    final poem = loaded.poem;
    final cubit = context.read<ReaderCubit>();
    await Navigator.of(context).push(
      RecitationPage.route(
        language: poem.language,
        target: RecitationTarget(
          poemId: poem.id,
          poemKey: poem.poemKey,
          poemTitle: poem.title,
          poemAuthorNames: poem.authorNames,
          poemBody: poem.body,
        ),
        onAuthorTap: onAuthorTap,
      ),
    );
    if (!context.mounted) return;
    await cubit.load(poem.id, poemKey: poem.poemKey, language: poem.language);
    onStudyChanged?.call();
  }

  Future<void> _practice(BuildContext context, ReaderLoaded loaded) async {
    StudyRepository? study;
    try {
      study = context.read<StudyRepository>();
    } on ProviderNotFoundException {
      study = null;
    }
    if (study == null) {
      await _recite(context, loaded);
      return;
    }
    final poem = loaded.poem;
    final cubit = context.read<ReaderCubit>();
    final rows = await study.chunksForPoem(poem.poemKey);
    if (!context.mounted) return;
    if (rows.isEmpty) {
      await _recite(context, loaded);
      return;
    }
    final items = [
      for (final row in rows)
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
    ];
    await Navigator.of(context)
        .push(ChunkReviewPage.route(chunks: items, onAuthorTap: onAuthorTap));
    if (!context.mounted) return;
    await cubit.load(poem.id, poemKey: poem.poemKey, language: poem.language);
    onStudyChanged?.call();
  }

  Future<void> _addToStudy(BuildContext context) async {
    final added = await context.read<ReaderCubit>().addToStudy();
    if (added && context.mounted) {
      onStudyChanged?.call();
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(context.l10n.addedToStudy)));
    }
  }

  Future<void> _confirmRemoveFromStudy(BuildContext context) async {
    final l10n = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.removeFromStudyTitle),
        content: Text(l10n.removeFromStudyBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogContext).colorScheme.error,
              foregroundColor: Theme.of(dialogContext).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.remove),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final removed = await context.read<ReaderCubit>().removeFromStudy();
    if (removed && context.mounted) {
      onStudyChanged?.call();
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l10n.removedFromStudy)));
      if (reviewMode) {
        if (onReviewCompleted != null) {
          onReviewCompleted!();
        } else {
          Navigator.of(context).pop(true);
        }
      }
    }
  }

  void Function(fsrs.Rating) _grade(BuildContext context) {
    return (rating) {
      unawaited(_submitGrade(context, rating));
    };
  }

  Future<void> _submitGrade(BuildContext context, fsrs.Rating rating) async {
    try {
      await context.read<ReaderCubit>().grade(rating);
      onStudyChanged?.call();
      if (!context.mounted) return;
      if (onReviewCompleted != null) {
        onReviewCompleted!();
      } else {
        Navigator.of(context).pop(true);
      }
    } on Object {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.l10n.reviewSaveFailed)),
        );
      }
    }
  }
}

class _ReaderBody extends StatelessWidget {
  const _ReaderBody({
    required this.state,
    required this.reviewMode,
    required this.scrollController,
    required this.onAddToStudy,
    required this.onPractice,
    required this.onRecite,
    this.onAuthorTap,
  });

  final ReaderState state;
  final bool reviewMode;
  final ScrollController scrollController;
  final VoidCallback onAddToStudy;
  final VoidCallback? onPractice;
  final VoidCallback? onRecite;
  final ValueChanged<String>? onAuthorTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return switch (state) {
      ReaderInitial() ||
      ReaderLoading() => const Center(child: CircularProgressIndicator()),
      ReaderDownloading(:final poem) => SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  poem.title,
                  style: theme.textTheme.headlineMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
                _buildAuthorAndYearWrap(
                  context,
                  poem: poem,
                  trailing: const [],
                ),
                if (poem.firstLine != null &&
                    poem.firstLine!.trim().isNotEmpty) ...[
                  const SizedBox(height: 28),
                  Text(
                    poem.firstLine!.trim(),
                    style: MnemeTypography.poemStyle(context)
                        .copyWith(color: scheme.onSurfaceVariant),
                  ),
                ],
                const SizedBox(height: 20),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 10),
                    Flexible(
                      child: Text(
                        l10n.downloadingPoemText,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
      ReaderMissing() => Center(child: Text(l10n.poemNotFound)),
      ReaderError(:final message) => Center(child: Text(message)),
      ReaderLoaded(
        :final poem,
        :final isInStudy,
        :final isEditedCorpus,
        :final userSourceUrl,
      ) =>
        SingleChildScrollView(
          controller: scrollController,
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    poem.title,
                    style: theme.textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 6),
                  _buildAuthorAndYearWrap(
                    context,
                    poem: poem,
                    trailing: [
                      if (isUserPoemKey(poem.poemKey))
                        Chip(
                          key: const ValueKey('reader-my-work-chip'),
                          visualDensity: VisualDensity.compact,
                          avatar: Icon(
                            Icons.edit_note,
                            size: 16,
                            color: scheme.secondary,
                          ),
                          label: Text(l10n.myWorkBadge),
                        )
                      else if (isEditedCorpus)
                        Chip(
                          key: const ValueKey('reader-edited-chip'),
                          visualDensity: VisualDensity.compact,
                          avatar: Icon(
                            Icons.edit_outlined,
                            size: 16,
                            color: scheme.tertiary,
                          ),
                          label: Text(l10n.editedWorkBadge),
                        ),
                      if (isInStudy && !reviewMode)
                        Chip(
                          key: const ValueKey('reader-in-study-chip'),
                          visualDensity: VisualDensity.compact,
                          avatar: Icon(
                            Icons.school_outlined,
                            size: 16,
                            color: scheme.primary,
                          ),
                          label: Text(l10n.inStudy),
                        ),
                    ],
                  ),
                  if (!reviewMode) ...[
                    const SizedBox(height: 20),
                    Wrap(
                      spacing: 12,
                      runSpacing: 10,
                      children: [
                        FilledButton.icon(
                          key: const ValueKey('reader-recite-button'),
                          onPressed: onRecite,
                          icon: const Icon(Icons.mic),
                          label: Text(l10n.recite),
                        ),
                        if (isInStudy)
                          FilledButton.tonalIcon(
                            key: const ValueKey('reader-practice-button'),
                            onPressed: onPractice,
                            icon: const Icon(Icons.school_outlined),
                            label: Text(l10n.practice),
                          )
                        else
                          OutlinedButton.icon(
                            key: const ValueKey('reader-study-button'),
                            onPressed: onAddToStudy,
                            icon: const Icon(Icons.bookmark_add_outlined),
                            label: Text(l10n.addToStudy),
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 28),
                  SelectionArea(
                    child: Text(
                      poem.body,
                      style: MnemeTypography.poemStyle(context),
                    ),
                  ),
                  if (poemAttributionFromKey(
                        poem.poemKey,
                        poetreeId: poem.poetreeId,
                      )
                      case final source?)
                    _buildSourceAttribution(context, source)
                  else if (userSourceUrl != null)
                    _buildSourceFooter(
                      context,
                      label: l10n.sourceAttributionImported,
                      url: userSourceUrl,
                    ),
                  const SizedBox(height: 40),
                ],
              ),
            ),
          ),
        ),
    };
  }

  Widget _buildAuthorAndYearWrap(
    BuildContext context, {
    required Poem poem,
    required List<Widget> trailing,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final authorNames = poem.authorNames;
    final year = poem.year;
    final language = poem.language;
    return Wrap(
      spacing: 10,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (authorNames.trim().isNotEmpty)
          AuthorLinks(
            authorNames: authorNames,
            onAuthorTap: (author) {
              if (onAuthorTap != null) {
                onAuthorTap!(author);
                return;
              }
              Navigator.of(context).push(
                AuthorPage.route(
                  authorName: author,
                  activeLanguages: [language],
                ),
              );
            },
            style: theme.textTheme.titleMedium,
            keyPrefix: 'reader-author-link',
          ),
        if (year != null && year.trim().isNotEmpty)
          Text(
            year.trim(),
            style: theme.textTheme.titleMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ...trailing,
      ],
    );
  }

  Widget _buildSourceAttribution(
    BuildContext context,
    PoemSourceAttribution attribution,
  ) {
    final l10n = context.l10n;
    final label = switch (attribution.kind) {
      PoemSourceKind.poeTree => l10n.sourceAttributionPoeTree,
      PoemSourceKind.russianWikisource =>
        l10n.sourceAttributionRussianWikisource,
      PoemSourceKind.englishWikisource =>
        l10n.sourceAttributionEnglishWikisource,
    };
    return _buildSourceFooter(
      context,
      label: label,
      url: attribution.sourceUrl,
      poemUrl: attribution.poemUrl,
    );
  }

  Widget _buildSourceFooter(
    BuildContext context, {
    required String label,
    required String? url,
    String? poemUrl,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final style = theme.textTheme.bodySmall?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    final validUrl = url != null ? validateExternalHttpUrl(url) : null;
    final validPoemUrl = poemUrl != null
        ? validateExternalHttpUrl(poemUrl)
        : null;

    return Padding(
      padding: const EdgeInsets.only(top: 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Divider(height: 1),
          const SizedBox(height: 12),
          Column(
            key: const ValueKey('reader-source-attribution'),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SelectionArea(child: Text(label, style: style)),
              if (validPoemUrl != null) ...[
                const SizedBox(height: 2),
                InkWell(
                  key: const ValueKey('reader-source-poem-url-link'),
                  onTap: () => unawaited(_openOrCopyUrl(context, validPoemUrl)),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Text(
                      poemUrl!,
                      style: style?.copyWith(
                        color: scheme.primary,
                        decoration: TextDecoration.underline,
                        decorationColor: scheme.primary,
                      ),
                    ),
                  ),
                ),
              ],
              if (url != null) ...[
                const SizedBox(height: 2),
                if (validUrl != null)
                  InkWell(
                    key: const ValueKey('reader-source-url-link'),
                    onTap: () => unawaited(_openOrCopyUrl(context, validUrl)),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Text(
                        url,
                        style: style?.copyWith(
                          color: scheme.primary,
                          decoration: TextDecoration.underline,
                          decorationColor: scheme.primary,
                        ),
                      ),
                    ),
                  )
                else
                  SelectionArea(child: Text(url, style: style)),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _openOrCopyUrl(BuildContext context, String url) async {
    final opened = await openExternalUrl(url);
    if (opened || !context.mounted) return;
    await Clipboard.setData(ClipboardData(text: url));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(context.l10n.linkCopied)));
  }
}
