import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:mneme/recitation/engine/tinyasr_bindings.dart';
import 'package:mneme/recitation/engine/transcribe_exceptions.dart';

/// Reads [path] and gunzips it if it starts with the gzip magic header.
Uint8List readPossiblyGzippedFile(String path) {
  final raw = File(path).readAsBytesSync();
  if (raw.length >= 2 && raw[0] == 0x1f && raw[1] == 0x8b) {
    return Uint8List.fromList(gzip.decode(raw));
  }
  return raw;
}

/// Transcription engine backed by `tinyasr` (`libtinyasr.so`).
class TinyAsrEngine {
  TinyAsrEngine(
    this._modelPath, {
    required String vadModelPath,
    String? language,
    List<String> vocabulary = const [],
    String? contextTitle,
    String? contextText,
    double contextScore = 0,
    TinyAsrBindings Function()? open,
  }) : _vadModelPath = vadModelPath,
       _language = language,
       _vocabulary = List<String>.unmodifiable(vocabulary),
       _contextTitle = contextTitle?.trim(),
       _contextText = contextText?.trim(),
       _contextScore = contextScore,
       _open = open ?? TinyAsrBindings.new {
    try {
      _bindings = _open();
      // A missing native library reports as ArgumentError; catch it here
      // so it becomes unavailability instead of a crash.
      // ignore: avoid_catching_errors
    } on ArgumentError catch (e) {
      throw TranscribeEngineUnavailable('${e.message}');
    }
  }

  final String _modelPath;
  final String _vadModelPath;
  final String? _language;
  final TinyAsrBindings Function() _open;
  late final TinyAsrBindings _bindings;

  List<String> _vocabulary;
  String? _contextTitle;
  String? _contextText;
  double _contextScore;
  var _hasAppliedContext = false;

  ffi.Pointer<ffi.Void> _models = ffi.nullptr;
  ffi.Pointer<ffi.Void> _session = ffi.nullptr;
  final List<_TinyAsrWord> _committed = [];
  List<_TinyAsrWord> _partial = const [];
  var _active = false;
  var _disposed = false;

  /// Library version, for diagnostics.
  String get version => 'tinyasr-v${_bindings.version()}';

  bool get _hasExplicitContext =>
      (_contextTitle != null && _contextTitle!.isNotEmpty) ||
      (_contextText != null && _contextText!.isNotEmpty);

  /// Updates reference-text vocabulary terms used as a context-biasing
  /// fallback when no raw [setContext] text is provided.
  void setVocabulary(List<String> vocabulary) {
    _vocabulary = List<String>.unmodifiable(vocabulary);
    if (_session != ffi.nullptr && !_hasExplicitContext) {
      _applyContext();
    }
  }

  /// Updates raw expected-text context biasing for `tinyasr` full-context
  /// re-decodes. Passing null/empty values clears explicit context (falling
  /// back to vocabulary if present).
  void setContext({String? title, String? text, double? score}) {
    _contextTitle = title?.trim();
    _contextText = text?.trim();
    if (score != null) _contextScore = score;
    if (_session != ffi.nullptr) {
      _applyContext();
    }
  }

  void _applyContext({bool skipIfEmpty = false}) {
    if (_hasExplicitContext) {
      _bindings.sessionSetContext(
        _session,
        title: _contextTitle,
        description: _contextText,
        score: _contextScore,
      );
      _hasAppliedContext = true;
    } else if (_vocabulary.isNotEmpty) {
      _bindings.sessionSetContext(
        _session,
        description: _vocabulary.join(' '),
        score: _contextScore,
      );
      _hasAppliedContext = true;
    } else if (!skipIfEmpty && _hasAppliedContext) {
      _bindings.sessionSetContext(_session);
      _hasAppliedContext = false;
    }
  }

  /// Decompresses and loads the `.tzf.gz` and `silero_vad.onnx.gz` models.
  Future<void> prepare() async {
    _requireLive();
    if (_models != ffi.nullptr) return;
    final modelPath = _modelPath;
    final vadPath = _vadModelPath;
    final Uint8List asrBytes;
    final Uint8List vadBytes;
    try {
      (asrBytes, vadBytes) = await Isolate.run(
        () => (
          readPossiblyGzippedFile(modelPath),
          readPossiblyGzippedFile(vadPath),
        ),
      );
    } on Object catch (error) {
      throw TranscribeEngineException(
        'cannot read tinyasr model files: $error',
      );
    }
    if (_disposed) return;
    final models = _bindings.loadModels(asrBytes, vadBytes);
    _bindings.setThreads(models, Platform.numberOfProcessors.clamp(1, 4));
    _models = models;
  }

  /// Starts a new live recognition session.
  void begin() {
    _requireLive();
    if (_models == ffi.nullptr) {
      throw const TranscribeEngineException('tinyasr models not prepared');
    }
    _freeSession();
    _committed.clear();
    _partial = const [];
    _session = _bindings.sessionNew(
      _models,
      langs: _language,
      startLang: _language,
    );
    _hasAppliedContext = false;
    _applyContext(skipIfEmpty: true);
    _active = true;
  }

  /// Feeds 16 kHz mono float32 PCM. Empty input is a no-op.
  void feed(Float32List pcm) {
    _requireLive();
    if (!_active || pcm.isEmpty) return;
    final eventsJson = _bindings.sessionPush(_session, pcm);
    _applyEventsJson(eventsJson);
  }

  /// Current authoritative transcript snapshot.
  String text() {
    _requireLive();
    if (!_active) return '';
    return _formatWords([..._committed, ..._partial]);
  }

  /// Ends input, flushes remaining text, and returns the final transcript.
  Future<String> finalize() async {
    _requireLive();
    if (!_active) return '';
    _active = false;
    try {
      final eventsJson = _bindings.sessionFinish(_session);
      _applyEventsJson(eventsJson);
      return _formatWords(_committed);
    } finally {
      _partial = const [];
      _committed.clear();
      _freeSession();
    }
  }

  /// Frees the session and loaded models. Idempotent.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _active = false;
    _committed.clear();
    _partial = const [];
    _freeSession();
    if (_models != ffi.nullptr) {
      _bindings.freeModels(_models);
      _models = ffi.nullptr;
    }
  }

  void _freeSession() {
    if (_session != ffi.nullptr) {
      _bindings.sessionFree(_session);
      _session = ffi.nullptr;
    }
  }

  void _requireLive() {
    if (_disposed) {
      throw const TranscribeEngineException('engine is disposed');
    }
  }

  void _applyEventsJson(String raw) {
    if (raw.isEmpty) return;
    final decoded = json.decode(raw);
    if (decoded is! List) return;
    for (final item in decoded) {
      if (item is! Map<String, dynamic>) continue;
      switch (item['type']) {
        case 'commit':
          _committed.addAll(_parseWords(item['words']));
          _partial = const [];
        case 'replace':
          _committed
            ..clear()
            ..addAll(_parseWords(item['words']));
          _partial = const [];
        case 'partial':
          _partial = [
            ..._parseWords(item['open']),
            ..._parseWords(item['tail']),
          ];
      }
    }
  }

  static List<_TinyAsrWord> _parseWords(Object? raw) {
    if (raw is! List) return const [];
    final result = <_TinyAsrWord>[];
    for (final entry in raw) {
      if (entry is! Map<String, dynamic>) continue;
      final text = entry['text'];
      if (text is! String || text.isEmpty) continue;
      result.add(_TinyAsrWord(text, join: entry['join'] == true));
    }
    return result;
  }

  static String _formatWords(List<_TinyAsrWord> words) {
    final buffer = StringBuffer();
    for (final word in words) {
      if (buffer.isNotEmpty && !word.join) {
        buffer.write(' ');
      }
      buffer.write(word.text);
    }
    return buffer.toString().trim();
  }
}

class _TinyAsrWord {
  const _TinyAsrWord(this.text, {this.join = false});

  final String text;
  final bool join;
}
