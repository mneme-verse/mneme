import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/features/import/text_file_picker.dart';
import 'package:mneme/features/import/text_import_parser.dart';
import 'package:mneme/features/import/url_importer.dart';
import 'package:mneme/features/import/user_poem_utils.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/recitation/normalized_text.dart';
import 'package:mneme/recitation/poem_chunker.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';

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
    this.filePicker,
    this.urlFetcher,
    this.isWeb = kIsWeb,
    super.key,
  });

  final Poem? editingPoem;
  final ImportedWorkDraft? initialDraft;
  final String? initialUrl;
  final Future<PickedTextFile?> Function()? filePicker;
  final Future<ImportedWorkDraft> Function(String url)? urlFetcher;
  final bool isWeb;

  static Route<ImportPoemResult> route({
    Poem? editingPoem,
    ImportedWorkDraft? initialDraft,
    String? initialUrl,
    Future<PickedTextFile?> Function()? filePicker,
    Future<ImportedWorkDraft> Function(String url)? urlFetcher,
    bool isWeb = kIsWeb,
  }) {
    return MaterialPageRoute<ImportPoemResult>(
      builder: (_) => ImportPoemPage(
        editingPoem: editingPoem,
        initialDraft: initialDraft,
        initialUrl: initialUrl,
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
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _titleController;
  late final TextEditingController _authorController;
  late final TextEditingController _yearController;
  late final TextEditingController _bodyController;

  late String _language;
  late bool _languageManuallySet;
  bool _addToStudy = true;
  bool _saving = false;
  bool _loadingImport = false;
  String? _sourceUrl;
  int _chunkCount = 0;

  bool get _isEditing => widget.editingPoem != null;

  @override
  void initState() {
    super.initState();
    final editing = widget.editingPoem;
    final draft = widget.initialDraft;

    _titleController = TextEditingController(
      text: editing?.title ?? draft?.title ?? '',
    );
    _authorController = TextEditingController(
      text: editing?.authorNames ?? draft?.author ?? '',
    );
    _yearController = TextEditingController(
      text: editing?.year ?? draft?.year ?? '',
    );
    _bodyController = TextEditingController(
      text: editing?.body ?? draft?.body ?? '',
    );
    _sourceUrl = draft?.sourceUrl;

    if (editing != null) {
      _language = editing.language == 'en' ? 'en' : 'ru';
      _languageManuallySet = true;
    } else if (draft != null && draft.body.trim().isNotEmpty) {
      _language = draft.language == 'en' ? 'en' : 'ru';
      _languageManuallySet = false;
    } else {
      _language = 'ru';
      _languageManuallySet = false;
    }

    _chunkCount = _computeChunkCount(_bodyController.text);
    _bodyController.addListener(_onBodyChanged);

    final initialUrl = widget.initialUrl;
    if (!_isEditing && initialUrl != null && looksLikeHttpUrl(initialUrl)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_loadFromUrl(initialUrl));
      });
    }
  }

  @override
  void dispose() {
    _bodyController.removeListener(_onBodyChanged);
    _titleController.dispose();
    _authorController.dispose();
    _yearController.dispose();
    _bodyController.dispose();
    super.dispose();
  }

  void _onBodyChanged() {
    _updateChunkPreview();
    if (!_languageManuallySet && _bodyController.text.trim().isNotEmpty) {
      final detected = detectPoemLanguage(
        '${_titleController.text}\n${_bodyController.text}',
      );
      if (detected != _language && mounted) {
        setState(() => _language = detected);
      }
    }
  }

  int _computeChunkCount(String text) => text.trim().isEmpty
      ? 0
      : splitPoemIntoChunks(normalizeRecitationText(text)).length;

  void _updateChunkPreview() {
    final count = _computeChunkCount(_bodyController.text);
    if (count != _chunkCount && mounted) {
      setState(() => _chunkCount = count);
    }
  }

  void _applyDraft(ImportedWorkDraft draft) {
    if (draft.title.isNotEmpty) _titleController.text = draft.title;
    if (draft.author.isNotEmpty) _authorController.text = draft.author;
    if (draft.year.isNotEmpty) _yearController.text = draft.year;
    if (draft.body.isNotEmpty) _bodyController.text = draft.body;
    _sourceUrl = draft.sourceUrl ?? _sourceUrl;
    final nextLang = draft.language == 'en' ? 'en' : 'ru';
    _languageManuallySet = false;
    setState(() {
      _language = nextLang;
      _updateChunkPreview();
    });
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
    final normalized = normalizeImportedBody(raw);
    _bodyController.text = normalized;
    if (!_languageManuallySet) {
      setState(() {
        _language = detectPoemLanguage('${_titleController.text}\n$normalized');
      });
    }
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
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.importUrlFailed('$error'))),
      );
    } finally {
      if (mounted) setState(() => _loadingImport = false);
    }
  }

  PoetryRepository? _maybeReadPoetry() {
    try {
      return context.read<PoetryRepository>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  Future<void> _save() async {
    if (_saving || _loadingImport) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;

    final l10n = context.l10n;
    final study = context.read<StudyRepository>();
    final poetry = _maybeReadPoetry();
    final title = _titleController.text.trim();
    final author = _authorController.text.trim();
    final year = _yearController.text.trim();
    final body = normalizeImportedBody(_bodyController.text);

    setState(() => _saving = true);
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
        final updated = await study.updateUserPoem(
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
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Scaffold(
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
                          onSelectionChanged: (selection) {
                            setState(() {
                              _language = selection.first;
                              _languageManuallySet = true;
                            });
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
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
                      validator: (value) {
                        if (value == null || value.trim().isEmpty) {
                          return l10n.fieldBodyRequired;
                        }
                        if (normalizeRecitationText(value).tokens.isEmpty) {
                          return l10n.fieldBodyRequired;
                        }
                        return null;
                      },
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
            if (widget.isWeb) ...[
              const SizedBox(height: 10),
              Text(
                l10n.importUrlWebNote,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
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
