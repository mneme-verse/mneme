import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/download_error_formatter.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/app/web_session_controller.dart';
import 'package:mneme/app/web_session_state.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/import/poem_block_editor.dart';
import 'package:mneme/features/import/text_file_picker.dart';
import 'package:mneme/features/import/text_import_parser.dart';
import 'package:mneme/features/import/url_importer.dart';
import 'package:mneme/features/import/user_poem_utils.dart';
import 'package:mneme/features/import/view/poem_block_editor_view.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/recitation/normalized_text.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';

enum _EditorMode { blocks, text }

/// Result returned when closing [ImportPoemPage].
sealed class ImportPoemResult {
  const ImportPoemResult(this.poem);

  final Poem poem;
}

/// A new or edited user work was persisted.
class ImportPoemSaved extends ImportPoemResult {
  const ImportPoemSaved(super.poem, {required this.isEdit});

  final bool isEdit;
}

/// The user chose to open an already saved duplicate work instead of copying.
class ImportPoemOpenExisting extends ImportPoemResult {
  const ImportPoemOpenExisting(super.poem);
}

/// Full-screen editor for importing arbitrary works (manual entry, clipboard,
/// `.txt`/`.md` files, URLs, Android shares) and editing existing user works.
class ImportPoemPage extends StatefulWidget {
  const ImportPoemPage({
    this.editingPoem,
    this.initialDraft,
    this.initialUrl,
    this.restoredState,
    this.filePicker,
    this.urlFetcher,
    this.isWeb = kIsWeb,
    super.key,
  });

  final Poem? editingPoem;
  final ImportedWorkDraft? initialDraft;
  final String? initialUrl;
  final SavedImportPoemRoute? restoredState;
  final Future<PickedTextFile?> Function()? filePicker;
  final Future<ImportedWorkDraft> Function(String url)? urlFetcher;
  final bool isWeb;

  static Route<ImportPoemResult> route({
    Poem? editingPoem,
    ImportedWorkDraft? initialDraft,
    String? initialUrl,
    SavedImportPoemRoute? restoredState,
    Future<PickedTextFile?> Function()? filePicker,
    Future<ImportedWorkDraft> Function(String url)? urlFetcher,
    bool isWeb = kIsWeb,
  }) {
    return MaterialPageRoute<ImportPoemResult>(
      builder: (_) => ImportPoemPage(
        editingPoem: editingPoem,
        initialDraft: initialDraft,
        initialUrl: initialUrl,
        restoredState: restoredState,
        filePicker: filePicker,
        urlFetcher: urlFetcher,
        isWeb: isWeb,
      ),
    );
  }

  @override
  State<ImportPoemPage> createState() => _ImportPoemPageState();
}

class _ImportPoemPageState extends State<ImportPoemPage> {
  static const _busyReason = 'import_busy';

  final _formKey = GlobalKey<FormState>();
  final _blocksFieldKey = GlobalKey<FormFieldState<String>>();
  late final TextEditingController _titleController;
  late final TextEditingController _authorController;
  late final TextEditingController _yearController;
  late final TextEditingController _bodyController;
  WebSessionController? _webSession;
  Object? _routeToken;
  Timer? _syncTimer;

  List<EditablePoemBlock> _blocks = <EditablePoemBlock>[];
  int _nextBlockId = 0;
  List<HiddenImportBlock> _hiddenBlocks = const <HiddenImportBlock>[];
  bool _hiddenExpanded = false;
  List<StudyChunk> _existingChunks = const <StudyChunk>[];
  NormalizedText? _originalNormalized;
  bool _syncingBody = false;

  late _EditorMode _editorMode;
  late String _language;
  late bool _languageManuallySet;
  bool _addToStudy = true;
  bool _saving = false;
  bool _loadingImport = false;
  bool _allowPop = false;
  bool _wasDirty = false;
  String? _sourceUrl;
  int _chunkCount = 0;

  late final String _initialTitle;
  late final String _initialAuthor;
  late final String _initialYear;
  late final String _initialBody;
  late final String _initialLanguage;

  bool get _isEditing => widget.editingPoem != null;
  bool get _isEditingCorpus =>
      widget.editingPoem != null && !isUserPoemKey(widget.editingPoem!.poemKey);

  bool get _hasUnsavedChanges {
    if (_saving || _allowPop) return false;
    final currentBody = _editorMode == _EditorMode.blocks
        ? joinBlocksIntoBody(_blockTexts())
        : _bodyController.text;
    return _titleController.text != _initialTitle ||
        _authorController.text != _initialAuthor ||
        _yearController.text != _initialYear ||
        currentBody != _initialBody ||
        _language != _initialLanguage;
  }

  void _syncDirtyState() {
    final dirty = _hasUnsavedChanges;
    if (dirty != _wasDirty && mounted) {
      setState(() => _wasDirty = dirty);
    }
  }

  SavedImportPoemRoute get _savedRoute => SavedImportPoemRoute(
    editingPoemKey: widget.editingPoem?.poemKey,
    editingPoemId: widget.editingPoem?.id,
    editingPoemLanguage: widget.editingPoem?.language,
    title: _titleController.text,
    author: _authorController.text,
    year: _yearController.text,
    body: _editorMode == _EditorMode.blocks
        ? joinBlocksIntoBody(_blockTexts())
        : _bodyController.text,
    editorMode: _editorMode == _EditorMode.blocks ? 'blocks' : 'text',
    language: _language,
    languageManuallySet: _languageManuallySet,
    addToStudy: _addToStudy,
    sourceUrl: _sourceUrl,
  );

  void _syncSessionNow() {
    _syncTimer?.cancel();
    _syncTimer = null;
    final token = _routeToken;
    if (token != null) {
      _webSession?.updateRoute(token, _savedRoute);
    }
  }

  void _scheduleSessionSync() {
    _syncDirtyState();
    if (_routeToken == null) return;
    _syncTimer?.cancel();
    _syncTimer = Timer(const Duration(milliseconds: 200), _syncSessionNow);
  }

  void _syncSessionBusy() {
    _webSession?.setBusy(_busyReason, busy: _saving || _loadingImport);
  }

  @override
  void initState() {
    super.initState();
    final editing = widget.editingPoem;
    final draft = widget.initialDraft;
    final restored = widget.restoredState;

    _titleController = TextEditingController(
      text: restored?.title ?? editing?.title ?? draft?.title ?? '',
    );
    _authorController = TextEditingController(
      text: restored?.author ?? editing?.authorNames ?? draft?.author ?? '',
    );
    _yearController = TextEditingController(
      text: restored?.year ?? editing?.year ?? draft?.year ?? '',
    );
    _bodyController = TextEditingController(
      text: restored?.body ?? editing?.body ?? draft?.body ?? '',
    );
    _sourceUrl = restored?.sourceUrl ?? draft?.sourceUrl;
    _hiddenBlocks = List<HiddenImportBlock>.of(
      draft?.hiddenBlocks ?? const <HiddenImportBlock>[],
    );

    if (restored != null) {
      _language = restored.language == 'en' ? 'en' : 'ru';
      _languageManuallySet = restored.languageManuallySet;
      _addToStudy = restored.addToStudy;
      _editorMode = restored.editorMode == 'blocks'
          ? _EditorMode.blocks
          : _EditorMode.text;
      if (_editorMode == _EditorMode.blocks) {
        _replaceBlocksFromTexts(splitBodyIntoBlocks(_bodyController.text));
      }
      if (editing != null) {
        _originalNormalized = normalizeRecitationText(
          normalizeImportedBody(editing.body),
        );
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(_loadEditingChunks(editing.poemKey));
        });
      }
    } else if (editing != null) {
      _language = editing.language == 'en' ? 'en' : 'ru';
      _languageManuallySet = true;
      _editorMode = _EditorMode.blocks;
      _originalNormalized = normalizeRecitationText(
        normalizeImportedBody(editing.body),
      );
      _replaceBlocksFromTexts(splitBodyIntoBlocks(editing.body));
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_loadEditingChunks(editing.poemKey));
      });
    } else if (draft != null && draft.body.trim().isNotEmpty) {
      _language = draft.language == 'en' ? 'en' : 'ru';
      _languageManuallySet = false;
      _editorMode = _EditorMode.blocks;
      _replaceBlocksFromTexts(splitBodyIntoBlocks(draft.body));
    } else {
      _language = draft?.language == 'en' ? 'en' : 'ru';
      _languageManuallySet = false;
      _editorMode = _EditorMode.text;
    }

    _initialTitle = _titleController.text;
    _initialAuthor = _authorController.text;
    _initialYear = _yearController.text;
    _initialBody = _editorMode == _EditorMode.blocks
        ? joinBlocksIntoBody(_blockTexts())
        : _bodyController.text;
    _initialLanguage = _language;

    _chunkCount = _computeChunkCount(_bodyController.text);
    _titleController.addListener(_scheduleSessionSync);
    _authorController.addListener(_scheduleSessionSync);
    _yearController.addListener(_scheduleSessionSync);
    _bodyController.addListener(_onBodyChanged);

    _webSession = maybeReadWebSession(context);
    _routeToken = _webSession?.registerRoute(_savedRoute);
    _webSession?.registerFlushCallback(_syncSessionNow);

    final initialUrl = widget.initialUrl;
    if (restored == null &&
        !_isEditing &&
        initialUrl != null &&
        looksLikeHttpUrl(initialUrl)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_loadFromUrl(initialUrl));
      });
    }
  }

  @override
  void dispose() {
    _syncTimer?.cancel();
    _syncTimer = null;
    _webSession?.unregisterFlushCallback(_syncSessionNow);
    final token = _routeToken;
    if (token != null) {
      _webSession?.unregisterRoute(token);
    }
    _webSession?.setBusy(_busyReason, busy: false);
    _titleController.removeListener(_scheduleSessionSync);
    _authorController.removeListener(_scheduleSessionSync);
    _yearController.removeListener(_scheduleSessionSync);
    _bodyController.removeListener(_onBodyChanged);
    _disposeBlocks(_blocks);
    _titleController.dispose();
    _authorController.dispose();
    _yearController.dispose();
    _bodyController.dispose();
    super.dispose();
  }

  Future<void> _loadEditingChunks(String poemKey) async {
    final chunks = await context.read<StudyRepository>().chunksForPoem(poemKey);
    if (!mounted) return;
    setState(() => _existingChunks = chunks);
  }

  void _disposeBlocks(List<EditablePoemBlock> blocks) {
    for (final block in blocks) {
      block.dispose();
    }
  }

  void _replaceBlocksFromTexts(List<String> texts) {
    final old = _blocks;
    _blocks = [
      for (final text in texts)
        EditablePoemBlock(id: _nextBlockId++, text: text),
    ];
    if (old.isNotEmpty) {
      _disposeBlocks(old);
    }
  }

  List<String> _blockTexts() => [for (final b in _blocks) b.text];

  void _syncBodyFromBlocks({bool notifyState = true}) {
    final joined = joinBlocksIntoBody(_blockTexts());
    _syncingBody = true;
    _bodyController.text = joined;
    _syncingBody = false;
    _blocksFieldKey.currentState?.didChange(joined);
    _updateChunkPreview(notifyState: notifyState);
    _scheduleSessionSync();
    if (notifyState && _existingChunks.isNotEmpty && mounted) {
      setState(() {});
    }
    if (!_languageManuallySet && joined.trim().isNotEmpty) {
      final detected = detectPoemLanguage('${_titleController.text}\n$joined');
      if (detected != _language && mounted) {
        if (notifyState) {
          setState(() => _language = detected);
        } else {
          _language = detected;
        }
      }
    }
  }

  void _applyBlockTexts(List<String> texts) {
    setState(() {
      _replaceBlocksFromTexts(texts);
      _syncBodyFromBlocks(notifyState: false);
    });
  }

  void _onBodyChanged() {
    if (_syncingBody) return;
    _updateChunkPreview();
    _scheduleSessionSync();
    if (!_languageManuallySet && _bodyController.text.trim().isNotEmpty) {
      final detected = detectPoemLanguage(
        '${_titleController.text}\n${_bodyController.text}',
      );
      if (detected != _language && mounted) {
        setState(() => _language = detected);
        _syncSessionNow();
      }
    }
  }

  int _computeChunkCount(String text) => text.trim().isEmpty
      ? 0
      : splitPoemIntoChunks(normalizeRecitationText(text)).length;

  void _updateChunkPreview({bool notifyState = true}) {
    final count = _computeChunkCount(_bodyController.text);
    if (count != _chunkCount && mounted) {
      if (notifyState) {
        setState(() => _chunkCount = count);
      } else {
        _chunkCount = count;
      }
    }
  }

  void _switchMode(_EditorMode mode) {
    if (mode == _editorMode) return;
    setState(() {
      if (mode == _EditorMode.blocks) {
        _replaceBlocksFromTexts(splitBodyIntoBlocks(_bodyController.text));
      } else {
        _syncBodyFromBlocks(notifyState: false);
      }
      _editorMode = mode;
    });
    _syncSessionNow();
  }

  void _applyDraft(
    ImportedWorkDraft draft, {
    bool resetManualLanguage = true,
  }) {
    if (draft.title.isNotEmpty) _titleController.text = draft.title;
    if (draft.author.isNotEmpty) _authorController.text = draft.author;
    if (draft.year.isNotEmpty) _yearController.text = draft.year;
    _sourceUrl = draft.sourceUrl ?? _sourceUrl;
    final nextLang = draft.language == 'en' ? 'en' : 'ru';
    if (resetManualLanguage) {
      _languageManuallySet = false;
    }
    setState(() {
      _hiddenBlocks = List<HiddenImportBlock>.of(draft.hiddenBlocks);
      _hiddenExpanded = false;
      if (draft.body.isNotEmpty) {
        _replaceBlocksFromTexts(splitBodyIntoBlocks(draft.body));
        _syncBodyFromBlocks(notifyState: false);
        _editorMode = _EditorMode.blocks;
      }
      _language = nextLang;
      _updateChunkPreview(notifyState: false);
    });
    _syncSessionNow();
  }

  void _showUndoSnackBar(String message, List<String> snapshot) {
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          action: SnackBarAction(
            label: context.l10n.undo,
            onPressed: () {
              if (!mounted) return;
              _applyBlockTexts(snapshot);
            },
          ),
        ),
      );
  }

  void _handleSplitBlock(int index) {
    final texts = _blockTexts();
    final parts = splitBlockText(
      texts[index],
      cursorOffset: _blocks[index].cursorOffset,
    );
    if (parts.length != 2) return;
    final next = [
      ...texts.sublist(0, index),
      ...parts,
      ...texts.sublist(index + 1),
    ];
    _applyBlockTexts(next);
  }

  void _handleDeleteBlock(int index) {
    final snapshot = _blockTexts();
    _applyBlockTexts(deleteBlockAt(snapshot, index));
    _showUndoSnackBar(context.l10n.blockDeletedMessage, snapshot);
  }

  void _handleTrimAbove(int index) {
    final snapshot = _blockTexts();
    _applyBlockTexts(trimBlocksAbove(snapshot, index));
    _showUndoSnackBar(context.l10n.blocksTrimmedMessage(index), snapshot);
  }

  void _handleTrimBelow(int index) {
    final snapshot = _blockTexts();
    final removed = snapshot.length - index - 1;
    _applyBlockTexts(trimBlocksBelow(snapshot, index));
    _showUndoSnackBar(context.l10n.blocksTrimmedMessage(removed), snapshot);
  }

  void _handleMergePrevious(int index) {
    _applyBlockTexts(mergeBlockWithPrevious(_blockTexts(), index));
  }

  void _handleMergeNext(int index) {
    _applyBlockTexts(mergeBlockWithNext(_blockTexts(), index));
  }

  void _handleInsertAt(int index) {
    _applyBlockTexts(insertBlockAt(_blockTexts(), index));
  }

  void _handleRestoreHidden(int index) {
    final restored = _hiddenBlocks[index];
    final nextHidden = List<HiddenImportBlock>.of(_hiddenBlocks)
      ..removeAt(index);
    final texts = _blockTexts();
    final nextTexts = restored.placement == HiddenBlockPlacement.top
        ? insertBlockAt(texts, 0, restored.text)
        : insertBlockAt(texts, texts.length, restored.text);
    setState(() {
      _hiddenBlocks = nextHidden;
      if (nextHidden.isEmpty) _hiddenExpanded = false;
      _replaceBlocksFromTexts(nextTexts);
      _syncBodyFromBlocks(notifyState: false);
    });
  }

  List<BlockProgressBadge?> _currentBlockBadges() {
    if (!_isEditing || _existingChunks.isEmpty || _originalNormalized == null) {
      return List<BlockProgressBadge?>.filled(_blocks.length, null);
    }
    return matchBlockChunkBadges(
      existingChunks: _existingChunks,
      originalNormalized: _originalNormalized!,
      blocks: _blockTexts(),
    );
  }

  Future<void> _pasteFromClipboard() async {
    final l10n = context.l10n;
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final raw = data?.text?.trim() ?? '';
    if (!mounted) return;
    if (raw.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.clipboardEmpty)),
      );
      return;
    }
    if (looksLikeHttpUrl(raw)) {
      await _loadFromUrl(raw);
      return;
    }
    final cleaned = cleanImportedMetadata(
      ImportedWorkDraft(
        title: _titleController.text,
        author: _authorController.text,
        year: _yearController.text,
        body: raw,
      ),
    );
    _applyDraft(
      cleaned.copyWith(
        language: _languageManuallySet
            ? _language
            : detectPoemLanguage('${cleaned.title}\n${cleaned.body}'),
      ),
      resetManualLanguage: !_languageManuallySet,
    );
  }

  Future<void> _pickFile() async {
    final l10n = context.l10n;
    try {
      final picker = widget.filePicker ?? pickTextFile;
      final picked = await picker();
      if (picked == null || !mounted) return;
      final draft = parseImportedTextFile(
        fileName: picked.fileName,
        bytes: picked.bytes,
      );
      _applyDraft(draft);
    } on Object catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.importFileReadError('$error'))),
      );
    }
  }

  Future<void> _promptUrl() async {
    final url = await showDialog<String>(
      context: context,
      builder: (_) => _UrlImportDialog(isWeb: widget.isWeb),
    );
    if (url == null || !mounted) return;
    await _loadFromUrl(url);
  }

  Future<void> _loadFromUrl(String url) async {
    final l10n = context.l10n;
    setState(() => _loadingImport = true);
    _syncSessionBusy();
    try {
      final fetcher =
          widget.urlFetcher ?? (u) => fetchWorkFromUrl(u, isWeb: widget.isWeb);
      final draft = await fetcher(url);
      if (!mounted) return;
      _applyDraft(draft);
    } on UrlImportCorsException {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.importUrlWebCorsError)),
      );
    } on Object catch (error) {
      if (!mounted) return;
      final friendly = formatKnownDownloadError(l10n, error);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(friendly ?? l10n.importUrlFailed('$error'))),
      );
    } finally {
      if (mounted) {
        setState(() => _loadingImport = false);
        _syncSessionBusy();
      }
    }
  }

  PoetryRepository? _maybeReadPoetry() {
    try {
      return context.read<PoetryRepository>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  String? _validateBody(String? value, AppLocalizations l10n) {
    if (value == null || value.trim().isEmpty) {
      return l10n.fieldBodyRequired;
    }
    if (normalizeRecitationText(value).tokens.isEmpty) {
      return l10n.fieldBodyRequired;
    }
    return null;
  }

  Future<void> _save() async {
    if (_saving || _loadingImport) return;
    if (_editorMode == _EditorMode.blocks) {
      _syncBodyFromBlocks(notifyState: false);
    }
    if (!(_formKey.currentState?.validate() ?? false)) return;

    final l10n = context.l10n;
    final study = context.read<StudyRepository>();
    final poetry = _maybeReadPoetry();
    final title = _titleController.text.trim();
    final author = _authorController.text.trim();
    final year = _yearController.text.trim();
    final body = normalizeImportedBody(_bodyController.text);

    setState(() => _saving = true);
    _syncSessionBusy();
    try {
      final editing = widget.editingPoem;
      if (editing != null) {
        if (editing.body != body) {
          final impact = await study.previewUserPoemEditImpact(
            poemKey: editing.poemKey,
            oldBody: editing.body,
            newBody: body,
          );
          if (!mounted) return;
          if (impact.resetStudiedChunks > 0) {
            final proceed = await showDialog<bool>(
              context: context,
              builder: (dialogContext) => AlertDialog(
                title: Text(l10n.editProgressWarningTitle),
                content: Text(
                  l10n.editProgressWarningBody(
                    impact.resetStudiedChunks,
                    impact.preservedChunks,
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(dialogContext).pop(false),
                    child: Text(l10n.cancel),
                  ),
                  FilledButton(
                    key: const ValueKey('import-confirm-edit-reset'),
                    onPressed: () => Navigator.of(dialogContext).pop(true),
                    child: Text(l10n.saveChanges),
                  ),
                ],
              ),
            );
            if (proceed != true || !mounted) return;
          }
        }
        final updated = _isEditingCorpus
            ? await study.saveCorpusPoemOverride(
                poemKey: editing.poemKey,
                originalBody: editing.body,
                title: title,
                authorNames: author,
                year: year.isEmpty ? null : year,
                body: body,
                language: editing.language,
              )
            : await study.updateUserPoem(
                poemKey: editing.poemKey,
                title: title,
                authorNames: author,
                year: year.isEmpty ? null : year,
                body: body,
                language: _language,
              );
        if (!mounted || updated == null) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.workUpdated)),
        );
        Navigator.of(context).pop(ImportPoemSaved(updated, isEdit: true));
        return;
      }

      final hash = computePoemContentHash(body);
      final duplicate = poetry != null
          ? await poetry.findPoemByContentHash(hash)
          : await study.findDuplicateUserPoem(body);
      if (!mounted) return;
      if (duplicate != null) {
        final action = await showDialog<String>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(l10n.duplicateWorkTitle),
            content: Text(l10n.duplicateWorkBody(duplicate.title)),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop('cancel'),
                child: Text(l10n.cancel),
              ),
              OutlinedButton(
                key: const ValueKey('import-duplicate-save-copy'),
                onPressed: () => Navigator.of(dialogContext).pop('copy'),
                child: Text(l10n.saveCopy),
              ),
              FilledButton(
                key: const ValueKey('import-duplicate-open'),
                onPressed: () => Navigator.of(dialogContext).pop('open'),
                child: Text(l10n.openExisting),
              ),
            ],
          ),
        );
        if (!mounted || action == null || action == 'cancel') return;
        if (action == 'open') {
          Navigator.of(context).pop(ImportPoemOpenExisting(duplicate));
          return;
        }
      }

      final saved = await study.createUserPoem(
        title: title,
        authorNames: author,
        year: year.isEmpty ? null : year,
        body: body,
        language: _language,
        sourceUrl: _sourceUrl,
        addToStudy: _addToStudy,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.workSaved)),
      );
      Navigator.of(context).pop(ImportPoemSaved(saved, isEdit: false));
    } finally {
      if (mounted) {
        setState(() => _saving = false);
        _syncSessionBusy();
      }
    }
  }

  Future<void> _confirmDiscard() async {
    final l10n = context.l10n;
    final discard = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: const ValueKey('import-discard-dialog'),
        title: Text(l10n.discardUnsavedTitle),
        content: Text(l10n.discardUnsavedBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: const ValueKey('import-confirm-discard'),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogContext).colorScheme.error,
              foregroundColor: Theme.of(dialogContext).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.discardChanges),
          ),
        ],
      ),
    );
    if (discard != true || !mounted) return;
    setState(() => _allowPop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).pop();
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return PopScope(
      canPop: !_hasUnsavedChanges,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _hasUnsavedChanges) {
          unawaited(_confirmDiscard());
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(_isEditing ? l10n.editWork : l10n.importWork),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: FilledButton(
                key: const ValueKey('import-save-button'),
                onPressed: (_saving || _loadingImport)
                    ? null
                    : () => unawaited(_save()),
                child: Text(_isEditing ? l10n.saveChanges : l10n.saveWork),
              ),
            ),
          ],
        ),
        body: Stack(
          children: [
            Form(
              key: _formKey,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
                    children: [
                      if (!_isEditing) ...[
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            FilledButton.tonalIcon(
                              key: const ValueKey('import-paste-button'),
                              onPressed: _loadingImport
                                  ? null
                                  : () => unawaited(_pasteFromClipboard()),
                              icon: const Icon(Icons.content_paste, size: 18),
                              label: Text(l10n.pasteFromClipboard),
                            ),
                            OutlinedButton.icon(
                              key: const ValueKey('import-file-button'),
                              onPressed: _loadingImport
                                  ? null
                                  : () => unawaited(_pickFile()),
                              icon: const Icon(
                                Icons.upload_file_outlined,
                                size: 18,
                              ),
                              label: Text(l10n.importFromFile),
                            ),
                            OutlinedButton.icon(
                              key: const ValueKey('import-url-button'),
                              onPressed: _loadingImport
                                  ? null
                                  : () => unawaited(_promptUrl()),
                              icon: const Icon(Icons.link, size: 18),
                              label: Text(l10n.importFromUrl),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                      ],
                      if (_loadingImport) ...[
                        Row(
                          children: [
                            const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            const SizedBox(width: 10),
                            Text(l10n.loadingUrl),
                          ],
                        ),
                        const SizedBox(height: 12),
                      ],
                      TextFormField(
                        key: const ValueKey('import-title-field'),
                        controller: _titleController,
                        textInputAction: TextInputAction.next,
                        decoration: InputDecoration(
                          labelText: l10n.fieldTitle,
                          border: const OutlineInputBorder(),
                        ),
                        validator: (value) =>
                            (value == null || value.trim().isEmpty)
                            ? l10n.fieldTitleRequired
                            : null,
                      ),
                      const SizedBox(height: 12),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            flex: 2,
                            child: TextFormField(
                              key: const ValueKey('import-author-field'),
                              controller: _authorController,
                              textInputAction: TextInputAction.next,
                              decoration: InputDecoration(
                                labelText: l10n.fieldAuthor,
                                hintText: l10n.fieldAuthorOptionalHint,
                                border: const OutlineInputBorder(),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: TextFormField(
                              key: const ValueKey('import-year-field'),
                              controller: _yearController,
                              textInputAction: TextInputAction.next,
                              decoration: InputDecoration(
                                labelText: l10n.fieldYear,
                                hintText: l10n.fieldYearOptionalHint,
                                border: const OutlineInputBorder(),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 12,
                        runSpacing: 8,
                        children: [
                          Text(
                            l10n.fieldLanguage,
                            style: theme.textTheme.labelLarge,
                          ),
                          SegmentedButton<String>(
                            key: const ValueKey('import-language-selector'),
                            segments: [
                              ButtonSegment<String>(
                                value: 'ru',
                                label: Text(l10n.languageRussian),
                              ),
                              ButtonSegment<String>(
                                value: 'en',
                                label: Text(l10n.languageEnglish),
                              ),
                            ],
                            selected: {_language},
                            onSelectionChanged: _isEditingCorpus
                                ? null
                                : (selection) {
                                    setState(() {
                                      _language = selection.first;
                                      _languageManuallySet = true;
                                    });
                                    _syncSessionNow();
                                  },
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        alignment: WrapAlignment.spaceBetween,
                        spacing: 12,
                        runSpacing: 8,
                        children: [
                          Text(
                            l10n.fieldBody,
                            style: theme.textTheme.labelLarge,
                          ),
                          SegmentedButton<_EditorMode>(
                            key: const ValueKey('import-mode-selector'),
                            segments: [
                              ButtonSegment<_EditorMode>(
                                value: _EditorMode.blocks,
                                label: Text(
                                  l10n.editorModeBlocks,
                                  key: const ValueKey('import-mode-blocks'),
                                ),
                                icon: const Icon(
                                  Icons.view_agenda_outlined,
                                  size: 16,
                                ),
                              ),
                              ButtonSegment<_EditorMode>(
                                value: _EditorMode.text,
                                label: Text(
                                  l10n.editorModeText,
                                  key: const ValueKey('import-mode-text'),
                                ),
                                icon: const Icon(Icons.notes, size: 16),
                              ),
                            ],
                            selected: {_editorMode},
                            onSelectionChanged: (selection) {
                              _switchMode(selection.first);
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      if (_editorMode == _EditorMode.blocks)
                        FormField<String>(
                          key: _blocksFieldKey,
                          initialValue: _bodyController.text,
                          validator: (value) => _validateBody(value, l10n),
                          builder: (field) => Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              PoemBlockEditorView(
                                blocks: _blocks,
                                badges: _currentBlockBadges(),
                                hiddenBlocks: _hiddenBlocks,
                                hiddenExpanded: _hiddenExpanded,
                                onToggleHidden: () {
                                  setState(
                                    () => _hiddenExpanded = !_hiddenExpanded,
                                  );
                                },
                                onRestoreHidden: _handleRestoreHidden,
                                onSplit: _handleSplitBlock,
                                onDelete: _handleDeleteBlock,
                                onMergePrevious: _handleMergePrevious,
                                onMergeNext: _handleMergeNext,
                                onTrimAbove: _handleTrimAbove,
                                onTrimBelow: _handleTrimBelow,
                                onInsertAt: _handleInsertAt,
                                onBlockChanged: _syncBodyFromBlocks,
                              ),
                              if (field.hasError) ...[
                                const SizedBox(height: 6),
                                Text(
                                  field.errorText!,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: scheme.error,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        )
                      else
                        TextFormField(
                          key: const ValueKey('import-body-field'),
                          controller: _bodyController,
                          minLines: 8,
                          maxLines: null,
                          keyboardType: TextInputType.multiline,
                          style: MnemeTypography.poemStyle(context),
                          decoration: InputDecoration(
                            labelText: l10n.fieldBody,
                            hintText: l10n.fieldBodyHint,
                            alignLabelWithHint: true,
                            border: const OutlineInputBorder(),
                          ),
                          validator: (value) => _validateBody(value, l10n),
                        ),
                      const SizedBox(height: 8),
                      Row(
                        key: const ValueKey('import-chunk-preview'),
                        children: [
                          Icon(
                            Icons.view_agenda_outlined,
                            size: 16,
                            color: scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              l10n.chunkCountPreview(_chunkCount),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (!_isEditing) ...[
                        const SizedBox(height: 8),
                        CheckboxListTile(
                          key: const ValueKey('import-add-to-study'),
                          contentPadding: EdgeInsets.zero,
                          controlAffinity: ListTileControlAffinity.leading,
                          value: _addToStudy,
                          onChanged: (value) {
                            setState(() => _addToStudy = value ?? true);
                            _syncSessionNow();
                          },
                          title: Text(l10n.addToStudyImmediately),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _UrlImportDialog extends StatefulWidget {
  const _UrlImportDialog({required this.isWeb});

  final bool isWeb;

  @override
  State<_UrlImportDialog> createState() => _UrlImportDialogState();
}

class _UrlImportDialogState extends State<_UrlImportDialog> {
  final _controller = TextEditingController();
  String? _errorText;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final value = _controller.text.trim();
    if (!looksLikeHttpUrl(value)) {
      setState(() => _errorText = context.l10n.importUrlInvalid);
      return;
    }
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final noteStyle = Theme.of(context).textTheme.bodySmall?.copyWith(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    return AlertDialog(
      title: Text(l10n.importUrlTitle),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: const ValueKey('import-url-dialog-input'),
              controller: _controller,
              autofocus: true,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(
                hintText: l10n.importUrlHint,
                errorText: _errorText,
                border: const OutlineInputBorder(),
              ),
              onSubmitted: (_) => _submit(),
            ),
            const SizedBox(height: 10),
            Text(
              l10n.importUrlPersonalUseNote,
              style: noteStyle,
            ),
            if (widget.isWeb) ...[
              const SizedBox(height: 6),
              Text(
                l10n.importUrlWebNote,
                style: noteStyle,
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          key: const ValueKey('import-url-dialog-fetch'),
          onPressed: _submit,
          child: Text(l10n.importUrlButton),
        ),
      ],
    );
  }
}
