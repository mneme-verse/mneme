import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/app/download_error_formatter.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/app/web_session_controller.dart';
import 'package:mneme/app/web_session_state.dart';
import 'package:mneme/app/widgets/author_links.dart';
import 'package:mneme/app/widgets/download_progress_bar.dart';
import 'package:mneme/app/widgets/downloads_sheet.dart';
import 'package:mneme/app/widgets/fsrs_grade_bar.dart';
import 'package:mneme/app/widgets/theme_style_picker.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/features/author/view/author_page.dart';
import 'package:mneme/features/import/user_poem_utils.dart';
import 'package:mneme/features/import/view/import_poem_page.dart';
import 'package:mneme/features/reader/cubit/reader_cubit.dart';
import 'package:mneme/features/reader/poem_text_search.dart';
import 'package:mneme/features/recitation/cubit/recitation_cubit.dart';
import 'package:mneme/features/recitation/view/recitation_page.dart';
import 'package:mneme/features/search/voice/voice_model_download_dialog.dart';
import 'package:mneme/features/search/voice/voice_search_controller.dart';
import 'package:mneme/features/search/voice/voice_search_dock.dart';
import 'package:mneme/features/study/cubit/study_cubit.dart';
import 'package:mneme/features/study/view/chunk_review_page.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/auto_download_guard.dart';
import 'package:mneme/resources/download_manager_cubit.dart';
import 'package:mneme/resources/external_url_launcher.dart';
import 'package:mneme/resources/poem_attribution.dart';
import 'package:mneme/resources/resource_repository.dart';

/// Distraction-free poem reader. Centered serif reading column with pinned
/// `Search / recite` bar (with voice recitation targeting the open poem),
/// header `Add to study` or `Practice` action, overflow menu
/// (`Edit` / `Delete` for custom works and `Remove from study`), and pinned
/// `FsrsGradeBar` when embedded or opened in review mode.
class ReaderPage extends StatefulWidget {
  const ReaderPage({
    required this.poemId,
    this.poemKey,
    this.language,
    this.reviewMode = false,
    this.initialSearchQuery,
    this.speechModelId,
    this.voiceDriverFactory,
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
  final String? initialSearchQuery;
  final String? speechModelId;
  final VoiceDriverFactory? voiceDriverFactory;
  final ValueChanged<String>? onAuthorTap;
  final VoidCallback? onStudyChanged;
  final VoidCallback? onPoemChanged;
  final VoidCallback? onPoemDeleted;

  static Route<bool> route({
    required int poemId,
    String? poemKey,
    String? language,
    bool reviewMode = false,
    String? initialSearchQuery,
    String? speechModelId,
    VoiceDriverFactory? voiceDriverFactory,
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
        initialSearchQuery: initialSearchQuery,
        speechModelId: speechModelId,
        voiceDriverFactory: voiceDriverFactory,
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
        initialSearchQuery: widget.initialSearchQuery,
        speechModelId: widget.speechModelId,
        voiceDriverFactory: widget.voiceDriverFactory,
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
    this.initialSearchQuery,
    this.externalSearchQuery,
    this.speechModelId,
    this.voiceDriverFactory,
    this.onReviewCompleted,
    this.onAuthorTap,
    this.onStudyChanged,
    this.onPoemChanged,
    this.onPoemDeleted,
    super.key,
  });

  final bool reviewMode;
  final bool embedded;
  final String? initialSearchQuery;
  final String? externalSearchQuery;
  final String? speechModelId;
  final VoiceDriverFactory? voiceDriverFactory;
  final VoidCallback? onReviewCompleted;
  final ValueChanged<String>? onAuthorTap;
  final VoidCallback? onStudyChanged;
  final VoidCallback? onPoemChanged;
  final VoidCallback? onPoemDeleted;

  @override
  State<ReaderView> createState() => _ReaderViewState();
}

class _ReaderViewState extends State<ReaderView> {
  static final ButtonStyle _searchBarActionStyle = IconButton.styleFrom(
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    minimumSize: const Size(32, 40),
    padding: EdgeInsets.zero,
    shape: const CircleBorder(),
  );
  static final ButtonStyle _headerTonalActionStyle = FilledButton.styleFrom(
    visualDensity: VisualDensity.compact,
    padding: const EdgeInsets.symmetric(horizontal: 12),
    minimumSize: const Size(0, 36),
  );
  static final ButtonStyle _headerOutlinedActionStyle =
      OutlinedButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        minimumSize: const Size(0, 36),
      );

  final ScrollController _scrollController = ScrollController();
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  final GlobalKey _bodyKey = GlobalKey();
  AppPreferencesCubit? _prefsCubit;
  VoiceSearchController? _voice;
  RecitationHandoff? _activeRecitation;
  String? _recitationLanguage;
  String? _recitationModelId;
  final RecitationSessionController _recitationController =
      RecitationSessionController();
  Poem? _activePoem;
  String? _activePoemKey;
  String? _activePoemLanguage;
  String? _activePoemBody;
  String? _restoredPoemKey;
  double _currentScrollOffset = 0;
  double _lastSavedOffset = 0;
  double? _pendingRestoreOffset;

  String _query = '';
  bool _externalSearchDismissed = false;
  String? _cachedMatchBody;
  String? _cachedMatchQuery;
  List<PoemTextMatch> _matches = const [];
  int _activeMatchIndex = 0;
  bool _didAutoScrollInitialQuery = false;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_handleScrollOffset);
    _searchFocusNode.onKeyEvent = _handleSearchKeyEvent;
    final seed = (widget.initialSearchQuery ?? '').trim();
    if (seed.isNotEmpty) {
      _query = seed;
      _searchController.text = seed;
    }
    _initVoiceController();
    HardwareKeyboard.instance.addHandler(_handleGlobalKeyEvent);
  }

  bool _handleGlobalKeyEvent(KeyEvent event) {
    if (!mounted || reviewMode || event is! KeyDownEvent) return false;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;
    final key = event.logicalKey;
    final kb = HardwareKeyboard.instance;
    if (key == LogicalKeyboardKey.keyF &&
        (kb.isControlPressed || kb.isMetaPressed)) {
      _activateSearch();
      return true;
    }
    if (key == LogicalKeyboardKey.escape && _searchFocusNode.hasFocus) {
      _handleEscape();
      return true;
    }
    return false;
  }

  void _initVoiceController() {
    if (widget.reviewMode) return;
    PoetryRepository? poetry;
    try {
      poetry = context.read<PoetryRepository>();
    } on ProviderNotFoundException {
      return;
    }
    _voice = VoiceSearchController(
      poetryRepository: poetry,
      resources: _maybeRead<ResourceRepository>(context),
      downloadManager: maybeReadDownloadManager(context),
      phonemizer: maybeReadPhonemizer(context),
      numberNormalizer: maybeReadNumberNormalizer(context),
      autoDownloadGuard: _maybeRead<AutoDownloadGuard>(context),
      driverFactory: widget.voiceDriverFactory,
      onTranscriptChanged: _setQueryFromVoice,
      onClearQuery: _clearSearchQuery,
      onEscalate: _handleVoiceEscalation,
      onLanguagePersisted: (lang) =>
          unawaited(_prefsCubit?.setLastVoiceLanguage(lang)),
      modelNameResolver: (modelId) =>
          localizedSpeechModelName(context.l10n, modelId),
    );
  }

  RecitationTarget? _buildRecitationTarget() {
    final poem = _activePoem;
    if (poem == null) return null;
    return RecitationTarget(
      poemId: poem.id,
      poemKey: poem.poemKey,
      poemTitle: poem.title,
      poemAuthorNames: poem.authorNames,
      language: poem.language,
      poemBody: poem.body,
    );
  }

  void _applyReturnedSearchQuery(String query) {
    if (!mounted) return;
    _setQueryFromVoice(query);
  }

  void _closeInlineRecitation() {
    _recitationController.reset();
    _activeRecitation = null;
    _recitationLanguage = null;
    _recitationModelId = null;
  }

  void _handleVoiceEscalation(RecitationHandoff handoff) {
    if (!mounted) {
      // coverage:ignore-start
      unawaited(handoff.driver.dispose());
      unawaited(handoff.cubit.close());
      return;
      // coverage:ignore-end
    }
    final lang = _voice?.activeLanguage ?? 'en';
    final modelId = resolveSpeechModelForVoice(
      context,
      language: lang,
      overrideModelId: widget.speechModelId,
    );
    _recitationController.prepareForHandoff(
      isListening: handoff.driver.isListening,
    );
    setState(() {
      _activeRecitation = handoff;
      _recitationLanguage = lang;
      _recitationModelId = modelId;
    });
  }

  T? _maybeRead<T>(BuildContext context) {
    try {
      return context.read<T>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _prefsCubit = _maybeReadPrefs(context);
  }

  @override
  void didUpdateWidget(covariant ReaderView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.embedded &&
        widget.externalSearchQuery != oldWidget.externalSearchQuery) {
      _externalSearchDismissed = false;
      if (_query.trim().isEmpty) {
        final body = _activePoemBody;
        final nextQuery = (widget.externalSearchQuery ?? '').trim();
        if (body != null) {
          _syncMatches(body, nextQuery);
          if (_matches.isNotEmpty) {
            _activeMatchIndex = 0;
            _scheduleScrollToMatch(0);
          }
        }
      }
    }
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

  String get _effectiveQuery {
    if (reviewMode) return '';
    if (embedded && _query.trim().isEmpty) {
      return _externalSearchDismissed
          ? ''
          : (widget.externalSearchQuery ?? '').trim();
    }
    return _query.trim();
  }

  void _syncMatches(String body, String query) {
    if (_cachedMatchBody == body && _cachedMatchQuery == query) return;
    _cachedMatchBody = body;
    _cachedMatchQuery = query;
    _matches = findPoemTextMatches(body, query);
    if (_matches.isEmpty || _activeMatchIndex >= _matches.length) {
      _activeMatchIndex = 0;
    }
  }

  KeyEventResult _handleSearchKeyEvent(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.enter &&
        HardwareKeyboard.instance.isShiftPressed) {
      _previousMatch();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _activateSearch() {
    if (reviewMode) return;
    if (embedded && _query.isEmpty && !_externalSearchDismissed) {
      final external = (widget.externalSearchQuery ?? '').trim();
      if (external.isNotEmpty) {
        setState(() {
          _query = external;
          _searchController.value = TextEditingValue(
            text: external,
            selection: TextSelection.collapsed(offset: external.length),
          );
        });
      }
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocusNode.requestFocus();
    });
  }

  void _handleEscape() {
    if (reviewMode) return;
    if (_searchFocusNode.hasFocus) {
      _searchFocusNode.unfocus();
    }
  }

  void _clearSearchQuery() {
    _voice?.discardPendingFinalTranscript();
    _searchController.clear();
    setState(() {
      _query = '';
      _externalSearchDismissed = true;
      _activeMatchIndex = 0;
      final body = _activePoemBody;
      if (body != null) {
        _syncMatches(body, '');
      }
    });
  }

  void _setQueryFromVoice(String value) {
    if (!mounted) return;
    _searchController.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
    setState(() {
      _query = value;
      if (value.trim().isNotEmpty) _externalSearchDismissed = false;
      _activeMatchIndex = 0;
    });
    final body = _activePoemBody;
    if (body != null) {
      _syncMatches(body, _effectiveQuery);
      if (_matches.isNotEmpty) {
        _scheduleScrollToMatch(0);
      }
    }
  }

  void _onSearchChanged(String value) {
    _stopVoiceIfOpen();
    _voice?.discardPendingFinalTranscript();
    setState(() {
      _closeInlineRecitation();
      _query = value;
      if (value.trim().isNotEmpty) _externalSearchDismissed = false;
      _activeMatchIndex = 0;
    });
    final body = _activePoemBody;
    if (body != null) {
      _syncMatches(body, _effectiveQuery);
      if (_matches.isNotEmpty) {
        _scheduleScrollToMatch(0);
      }
    }
  }

  void _nextMatch() {
    if (_matches.isEmpty) return;
    final next = (_activeMatchIndex + 1) % _matches.length;
    setState(() => _activeMatchIndex = next);
    _scheduleScrollToMatch(next);
  }

  void _previousMatch() {
    if (_matches.isEmpty) return;
    final prev = (_activeMatchIndex - 1 + _matches.length) % _matches.length;
    setState(() => _activeMatchIndex = prev);
    _scheduleScrollToMatch(prev);
  }

  void _scheduleScrollToMatch(int index) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _scrollToMatch(index);
    });
  }

  void _scrollToMatch(int index) {
    final body = _activePoemBody;
    if (body == null ||
        index < 0 ||
        index >= _matches.length ||
        !_scrollController.hasClients) {
      return;
    }
    final bodyContext = _bodyKey.currentContext;
    if (bodyContext == null) return;
    final bodyBox = bodyContext.findRenderObject() as RenderBox?;
    if (bodyBox == null || !bodyBox.hasSize) return;

    final match = _matches[index];
    final style = MnemeTypography.poemStyle(bodyContext);
    final painter = TextPainter(
      text: TextSpan(text: body, style: style),
      textDirection: Directionality.of(bodyContext),
      textScaler: MediaQuery.textScalerOf(bodyContext),
    )..layout(maxWidth: bodyBox.size.width);
    final caretOffset = painter.getOffsetForCaret(
      TextPosition(offset: match.start),
      Rect.zero,
    );
    painter.dispose();

    final position = _scrollController.position;
    final viewportHeight = position.viewportDimension;
    final viewportObject = position.context.storageContext.findRenderObject();
    double bodyTopInScroll = 0;
    if (viewportObject is RenderBox) {
      bodyTopInScroll =
          bodyBox.localToGlobal(Offset.zero, ancestor: viewportObject).dy +
          _scrollController.offset;
    }
    final target = (bodyTopInScroll + caretOffset.dy - viewportHeight / 3)
        .clamp(0.0, position.maxScrollExtent);
    _scrollController.animateTo(
      target,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
  }

  void _stopVoiceIfOpen() {
    final voice = _voice;
    if (voice != null && voice.isOpen) {
      unawaited(voice.stopAndKeepQuery());
    }
  }

  Future<bool> _confirmVoiceModelDownload(String modelName, int sizeMb) {
    return confirmSpeechModelDownload(
      context,
      modelName: modelName,
      sizeMb: sizeMb,
    );
  }

  Future<void> _toggleVoiceSearch() async {
    final voice = _voice;
    if (voice == null) return;
    if (voice.phase == VoiceSearchPhase.listening ||
        voice.phase == VoiceSearchPhase.preparing ||
        voice.phase == VoiceSearchPhase.downloading) {
      await voice.stopAndKeepQuery();
      return;
    }
    final l10n = context.l10n;
    final lang =
        _activePoemLanguage ?? _prefsCubit?.state.lastVoiceLanguage ?? 'en';
    final modelId = resolveSpeechModelForVoice(
      context,
      language: lang,
      overrideModelId: widget.speechModelId,
    );
    await voice.start(
      language: lang,
      availableLanguages: [lang],
      modelId: modelId,
      target: _buildRecitationTarget(),
      confirmDownload: _confirmVoiceModelDownload,
      notificationText: l10n.recitationNotificationText,
      permissionDeniedMessage: l10n.microphonePermissionDenied,
    );
  }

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

  void _prepareReloadRestore() {
    _saveOffsetIfChanged(_activePoemKey, _currentScrollOffset);
    _pendingRestoreOffset = _currentScrollOffset;
    _restoredPoemKey = null;
  }

  void _maybeRestoreScrollOffset(
    String poemKey, {
    required bool hasInitialMatches,
  }) {
    if (_restoredPoemKey == poemKey) return;
    _activePoemKey = poemKey;
    _restoredPoemKey = poemKey;
    final pending = _pendingRestoreOffset;
    _pendingRestoreOffset = null;
    if (pending == null && hasInitialMatches && !_didAutoScrollInitialQuery) {
      _didAutoScrollInitialQuery = true;
      _currentScrollOffset = 0;
      _lastSavedOffset = 0;
      _scheduleScrollToMatch(0);
      return;
    }
    final saved = pending ?? (_prefsCubit?.getReaderScrollOffset(poemKey) ?? 0);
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
    HardwareKeyboard.instance.removeHandler(_handleGlobalKeyEvent);
    _recitationController.dispose();
    _voice?.dispose();
    _searchFocusNode.dispose();
    _searchController.dispose();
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

  Widget _buildSearchBar(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final voice = _voice;
    final hasQuery = _effectiveQuery.isNotEmpty;
    final countText = _matches.isEmpty
        ? '0/0'
        : '${_activeMatchIndex + 1}/${_matches.length}';

    Widget clearButton() => IconButton(
      key: const ValueKey('reader-search-clear'),
      style: _searchBarActionStyle,
      tooltip: l10n.clearSearch,
      icon: const Icon(Icons.close, size: 20),
      onPressed: () {
        if (_activeRecitation != null) {
          setState(_closeInlineRecitation);
          _clearSearchQuery();
          return;
        }
        if (voice != null && voice.isOpen) {
          unawaited(voice.cancel(clearTranscript: true));
          return;
        }
        _clearSearchQuery();
      },
    );

    List<Widget> queryControls({required bool showClear}) => [
      if (hasQuery) ...[
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Text(
            countText,
            key: const ValueKey('reader-search-count'),
            style: theme.textTheme.labelMedium?.copyWith(
              color: _matches.isEmpty ? scheme.error : scheme.onSurfaceVariant,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        IconButton(
          key: const ValueKey('reader-search-prev'),
          style: _searchBarActionStyle,
          tooltip: l10n.previousMatch,
          icon: const Icon(Icons.keyboard_arrow_up, size: 20),
          onPressed: _matches.length > 1 ? _previousMatch : null,
        ),
        IconButton(
          key: const ValueKey('reader-search-next'),
          style: _searchBarActionStyle,
          tooltip: l10n.nextMatch,
          icon: const Icon(Icons.keyboard_arrow_down, size: 20),
          onPressed: _matches.length > 1 ? _nextMatch : null,
        ),
        if (showClear) clearButton(),
      ],
    ];

    void onSubmitted(String _) {
      _nextMatch();
      _searchFocusNode.requestFocus();
    }

    if (voice == null) {
      return VoiceSearchBar(
        key: const ValueKey('reader-search-input'),
        controller: _searchController,
        focusNode: _searchFocusNode,
        hintText: l10n.searchOrReciteHint,
        showVoiceButton: false,
        onChanged: _onSearchChanged,
        onSubmitted: onSubmitted,
        trailing: queryControls(showClear: true),
      );
    }

    return ListenableBuilder(
      listenable: Listenable.merge([voice, _recitationController]),
      builder: (context, _) {
        final isReciting = _activeRecitation != null;
        final voiceState = isReciting
            ? _recitationController.voiceState
            : switch (voice.phase) {
                VoiceSearchPhase.listening => VoiceButtonVisualState.listening,
                VoiceSearchPhase.preparing ||
                VoiceSearchPhase.downloading => VoiceButtonVisualState.busy,
                VoiceSearchPhase.idle ||
                VoiceSearchPhase.error => VoiceButtonVisualState.idle,
              };
        final isListening = voiceState == VoiceButtonVisualState.listening;
        return VoiceSearchBar(
          key: const ValueKey('reader-search-input'),
          controller: _searchController,
          focusNode: _searchFocusNode,
          hintText: l10n.searchOrReciteHint,
          voiceState: voiceState,
          isFinalizing: isReciting && _recitationController.isFinalizing,
          audioLevel: isReciting
              ? _recitationController.audioLevel
              : voice.audioLevel,
          silenceProgress: isReciting ? null : voice.silenceProgress,
          voiceButtonKey: const ValueKey('reader-voice-search-button'),
          onVoicePressed: isReciting
              ? _recitationController.toggle
              : () => unawaited(_toggleVoiceSearch()),
          onVoiceCancel: isListening
              ? (isReciting
                    ? _recitationController.cancel
                    : () => unawaited(voice.cancel(clearTranscript: true)))
              : null,
          onChanged: _onSearchChanged,
          onSubmitted: onSubmitted,
          trailing: isReciting
              ? [if (hasQuery && !isListening) clearButton()]
              : queryControls(showClear: !isListening),
        );
      },
    );
  }

  Widget? _buildVoiceDock(BuildContext context) {
    final voice = _voice;
    if (voice == null || reviewMode || _activeRecitation != null) return null;
    final lang =
        _activePoemLanguage ?? _prefsCubit?.state.lastVoiceLanguage ?? 'en';
    String? resolveModel(String selectedLang) => resolveSpeechModelForVoice(
      context,
      language: selectedLang,
      overrideModelId: selectedLang == lang ? widget.speechModelId : null,
    );
    return VoiceSearchDock(
      controller: voice,
      onCancel: () => unawaited(voice.cancel()),
      onRetry: () => unawaited(
        voice.retry(confirmDownload: _confirmVoiceModelDownload),
      ),
      modelIdResolver: resolveModel,
      onLanguageSelected: (selectedLang) => unawaited(
        voice.switchLanguage(
          selectedLang,
          modelId: resolveModel(selectedLang),
          confirmDownload: _confirmVoiceModelDownload,
        ),
      ),
    );
  }

  double _measureStudyActionWidth(BuildContext context, String label) {
    final style = Theme.of(context).textTheme.labelLarge;
    final painter = TextPainter(
      text: TextSpan(text: label, style: style),
      maxLines: 1,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final width = painter.width;
    painter.dispose();
    // 18px icon + 8px gap + 24px horizontal padding + 8px safety buffer.
    return width + 58;
  }

  Widget _buildStudyAction(
    BuildContext context,
    ReaderLoaded loaded, {
    required bool compact,
  }) {
    final l10n = context.l10n;
    if (loaded.isInStudy) {
      if (compact) {
        return IconButton.filledTonal(
          key: const ValueKey('reader-practice-button'),
          tooltip: l10n.practice,
          onPressed: () => unawaited(_practice(context, loaded)),
          icon: const Icon(Icons.school_outlined, size: 20),
        );
      }
      return FilledButton.tonalIcon(
        key: const ValueKey('reader-practice-button'),
        style: _headerTonalActionStyle,
        onPressed: () => unawaited(_practice(context, loaded)),
        icon: const Icon(Icons.school_outlined, size: 18),
        label: Text(l10n.practice, maxLines: 1, softWrap: false),
      );
    }
    if (compact) {
      return IconButton(
        key: const ValueKey('reader-study-button'),
        tooltip: l10n.addToStudy,
        onPressed: () => unawaited(_addToStudy(context)),
        icon: const Icon(Icons.bookmark_add_outlined),
      );
    }
    return OutlinedButton.icon(
      key: const ValueKey('reader-study-button'),
      style: _headerOutlinedActionStyle,
      onPressed: () => unawaited(_addToStudy(context)),
      icon: const Icon(Icons.bookmark_add_outlined, size: 18),
      label: Text(l10n.addToStudy, maxLines: 1, softWrap: false),
    );
  }

  Widget _buildAppBarStudyAction(
    BuildContext context,
    ReaderLoaded loaded, {
    required double availableWidth,
    required bool hasTypography,
    required bool showOverflow,
  }) {
    final leadingWidth =
        (ModalRoute.of(context)?.impliesAppBarDismissal ?? false) ? 56.0 : 16.0;
    final trailingWidth =
        (hasTypography ? 48.0 : 0.0) + (showOverflow ? 48.0 : 0.0);
    final label = loaded.isInStudy
        ? context.l10n.practice
        : context.l10n.addToStudy;
    final needed = _measureStudyActionWidth(context, label);

    Widget buildFor({required bool hasDownloads}) {
      final budget =
          availableWidth -
          leadingWidth -
          trailingWidth -
          (hasDownloads ? 48.0 : 0.0) -
          24.0;
      final compact = needed > budget;
      return Padding(
        padding: EdgeInsets.only(right: compact ? 0 : 4),
        child: _buildStudyAction(context, loaded, compact: compact),
      );
    }

    final manager = maybeReadDownloadManager(context);
    if (manager == null) return buildFor(hasDownloads: false);
    return BlocBuilder<DownloadManagerCubit, DownloadManagerState>(
      bloc: manager,
      buildWhen: (prev, curr) => prev.hasVisibleTasks != curr.hasVisibleTasks,
      builder: (context, state) =>
          buildFor(hasDownloads: state.hasVisibleTasks),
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
          _activePoem = loaded.poem;
          _activePoemLanguage = loaded.poem.language;
          _activePoemBody = loaded.poem.body;
          _syncMatches(loaded.poem.body, _effectiveQuery);
          _maybeRestoreScrollOffset(
            loaded.poem.poemKey,
            hasInitialMatches: _matches.isNotEmpty,
          );
        } else {
          _activePoem = null;
          _activePoemBody = null;
          _matches = const [];
          _cachedMatchBody = null;
          _cachedMatchQuery = null;
        }
        final isCustom = loaded != null && isUserPoemKey(loaded.poem.poemKey);
        final activePoem = _activePoem;
        final body = AnimatedSwitcher(
          duration: const Duration(milliseconds: 220),
          layoutBuilder: (currentChild, previousChildren) => Stack(
            fit: StackFit.expand,
            alignment: Alignment.topCenter,
            children: [
              ...previousChildren,
              ?currentChild,
            ],
          ),
          child: _activeRecitation != null
              ? RecitationPage(
                  key: ObjectKey(_activeRecitation),
                  embedded: true,
                  sessionController: _recitationController,
                  handoff: _activeRecitation,
                  language: _recitationLanguage,
                  availableLanguages: [?_recitationLanguage],
                  modelId: _recitationModelId,
                  target: _buildRecitationTarget(),
                  escalatedFromSearch: true,
                  onAuthorTap: onAuthorTap,
                  onStudyChanged: () {
                    if (!mounted || activePoem == null) return;
                    _prepareReloadRestore();
                    unawaited(
                      context.read<ReaderCubit>().load(
                        activePoem.id,
                        poemKey: activePoem.poemKey,
                        language: activePoem.language,
                      ),
                    );
                    onStudyChanged?.call();
                  },
                  onBackToSearch: (query) {
                    if (!mounted) return;
                    setState(_closeInlineRecitation);
                    _applyReturnedSearchQuery(query);
                    if (activePoem != null) {
                      _prepareReloadRestore();
                      unawaited(
                        context.read<ReaderCubit>().load(
                          activePoem.id,
                          poemKey: activePoem.poemKey,
                          language: activePoem.language,
                        ),
                      );
                    }
                    onStudyChanged?.call();
                  },
                )
              : NotificationListener<ScrollEndNotification>(
                  onNotification: (notification) {
                    _saveOffsetIfChanged(
                      _activePoemKey,
                      notification.metrics.pixels,
                    );
                    return false;
                  },
                  child: _ReaderBody(
                    state: state,
                    scrollController: _scrollController,
                    bodyKey: _bodyKey,
                    matches: _matches,
                    activeMatchIndex: _activeMatchIndex,
                    onRetry: () =>
                        unawaited(context.read<ReaderCubit>().retry()),
                    onAuthorTap: (author) {
                      _stopVoiceIfOpen();
                      final callback = onAuthorTap;
                      if (callback != null) {
                        callback(author);
                      } else {
                        Navigator.of(context).push(
                          AuthorPage.route(
                            authorName: author,
                            activeLanguages: [loaded!.poem.language],
                            speechModelId: widget.speechModelId,
                          ),
                        );
                      }
                    },
                  ),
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
        final voiceDock = _buildVoiceDock(context);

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

        final Widget content;
        if (embedded) {
          content = Column(
            children: [
              if (!reviewMode)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 12, 8),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final paneWidth = constraints.maxWidth + 32;
                      final hasQuery = _query.trim().isNotEmpty;
                      final widthThreshold = hasQuery ? 640.0 : 560.0;
                      var compact = paneWidth < widthThreshold;
                      if (loaded != null && !compact) {
                        final trailingWidth =
                            (typographyButton != null ? 52.0 : 0.0) +
                            (showOverflow ? 48.0 : 0.0);
                        final neededButtonWidth =
                            _measureStudyActionWidth(
                              context,
                              loaded.isInStudy
                                  ? l10n.practice
                                  : l10n.addToStudy,
                            ) +
                            8.0;
                        final minSearchWidth = hasQuery ? 300.0 : 220.0;
                        compact =
                            constraints.maxWidth -
                                trailingWidth -
                                neededButtonWidth <
                            minSearchWidth;
                      }
                      return Row(
                        children: [
                          Expanded(child: _buildSearchBar(context)),
                          if (loaded != null) ...[
                            SizedBox(width: compact ? 4 : 8),
                            _buildStudyAction(
                              context,
                              loaded,
                              compact: compact,
                            ),
                          ],
                          if (typographyButton != null) ...[
                            const SizedBox(width: 4),
                            typographyButton,
                          ],
                          if (showOverflow)
                            _buildOverflowMenu(
                              context,
                              loaded,
                              hasStudy: hasStudy,
                            ),
                        ],
                      );
                    },
                  ),
                )
              else if (showOverflow || typographyButton != null)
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
              ?voiceDock,
              ?bottomBar,
            ],
          );
        } else {
          content = LayoutBuilder(
            builder: (context, constraints) => Scaffold(
              appBar: AppBar(
                actions: [
                  if (loaded != null && !reviewMode)
                    _buildAppBarStudyAction(
                      context,
                      loaded,
                      availableWidth: constraints.maxWidth,
                      hasTypography: typographyButton != null,
                      showOverflow: showOverflow,
                    ),
                  const DownloadsActionButton(),
                  ?typographyButton,
                  if (showOverflow)
                    _buildOverflowMenu(context, loaded, hasStudy: hasStudy),
                ],
              ),
              body: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!reviewMode)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                      child: _buildSearchBar(context),
                    ),
                  Expanded(child: body),
                  ?voiceDock,
                ],
              ),
              bottomNavigationBar: bottomBar,
            ),
          );
        }

        return content;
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
    _stopVoiceIfOpen();
    final result = await Navigator.of(context)
        .push(ImportPoemPage.route(editingPoem: loaded.poem));
    if (!context.mounted || result == null) return;
    final poem = result.poem;
    _prepareReloadRestore();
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
    _prepareReloadRestore();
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
    _stopVoiceIfOpen();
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
          language: poem.language,
          poemBody: poem.body,
        ),
        onAuthorTap: onAuthorTap,
      ),
    );
    if (!context.mounted) return;
    _prepareReloadRestore();
    await cubit.load(poem.id, poemKey: poem.poemKey, language: poem.language);
    onStudyChanged?.call();
  }

  Future<void> _practice(BuildContext context, ReaderLoaded loaded) async {
    _stopVoiceIfOpen();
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
    _prepareReloadRestore();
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
    required this.scrollController,
    required this.bodyKey,
    required this.matches,
    required this.activeMatchIndex,
    required this.onRetry,
    this.onAuthorTap,
  });

  final ReaderState state;
  final ScrollController scrollController;
  final GlobalKey bodyKey;
  final List<PoemTextMatch> matches;
  final int activeMatchIndex;
  final VoidCallback onRetry;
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
                DownloadProgressBar(
                  key: const ValueKey('reader-downloading-progress'),
                  label: l10n.downloadingPoemText,
                  compact: true,
                ),
              ],
            ),
          ),
        ),
      ),
      ReaderMissing() => Center(child: Text(l10n.poemNotFound)),
      ReaderError(:final message) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, size: 36, color: scheme.error),
              const SizedBox(height: 12),
              Text(
                formatKnownDownloadError(l10n, message) ?? message,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              FilledButton.tonalIcon(
                key: const ValueKey('reader-retry-button'),
                onPressed: onRetry,
                icon: const Icon(Icons.refresh),
                label: Text(l10n.retry),
              ),
            ],
          ),
        ),
      ),
      ReaderLoaded(
        :final poem,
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
                    ],
                  ),
                  const SizedBox(height: 20),
                  SelectionArea(
                    child: _buildBodyText(context, poem.body),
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

  Widget _buildBodyText(BuildContext context, String body) {
    final poemStyle = MnemeTypography.poemStyle(context);
    if (matches.isEmpty) {
      return Text(body, key: bodyKey, style: poemStyle);
    }
    final scheme = Theme.of(context).colorScheme;
    final spans = <TextSpan>[];
    var cursor = 0;
    for (var i = 0; i < matches.length; i++) {
      final match = matches[i];
      if (match.start > cursor) {
        spans.add(TextSpan(text: body.substring(cursor, match.start)));
      }
      final isActive = i == activeMatchIndex;
      spans.add(
        TextSpan(
          text: body.substring(match.start, match.end),
          style: TextStyle(
            backgroundColor: isActive
                ? scheme.primary
                : scheme.primaryContainer.withValues(alpha: 0.55),
            color: isActive ? scheme.onPrimary : null,
          ),
        ),
      );
      cursor = match.end;
    }
    if (cursor < body.length) {
      spans.add(TextSpan(text: body.substring(cursor)));
    }
    return Text.rich(
      TextSpan(style: poemStyle, children: spans),
      key: bodyKey,
    );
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
    return Wrap(
      spacing: 10,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (authorNames.trim().isNotEmpty)
          AuthorLinks(
            authorNames: authorNames,
            onAuthorTap: onAuthorTap,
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
