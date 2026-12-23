// coverage:ignore-file
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:mneme/recitation/engine/recitation_engine_config.dart';
import 'package:mneme/recitation/engine/transcribe_exceptions.dart';
import 'package:mneme/recitation/engine/transcribe_progress.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/web_config.dart';

export 'package:mneme/recitation/engine/transcribe_exceptions.dart';
export 'package:mneme/recitation/engine/transcribe_progress.dart';

@JS('MnemeSherpaAsr.isAvailable')
external JSBoolean _jsIsAvailable();

@JS('MnemeSherpaAsr.prepare')
external JSPromise<JSString> _jsPrepare(
  JSString configJson,
  JSFunction? onProgress,
);

@JS('MnemeSherpaAsr.setCallbacks')
external void _jsSetCallbacks(
  JSString sessionId,
  JSFunction onTranscript,
  JSFunction onError,
);

@JS('MnemeSherpaAsr.setVocabulary')
external void _jsSetVocabulary(JSString sessionId, JSString vocabJson);

@JS('MnemeSherpaAsr.begin')
external void _jsBegin(JSString sessionId);

@JS('MnemeSherpaAsr.feed')
external void _jsFeed(JSString sessionId, JSFloat32Array pcm);

@JS('MnemeSherpaAsr.getText')
external JSString _jsGetText(JSString sessionId);

@JS('MnemeSherpaAsr.finalize')
external JSPromise<JSString> _jsFinalize(JSString sessionId);

@JS('MnemeSherpaAsr.dispose')
external void _jsDispose(JSString sessionId);

@JS('MnemeTinyAsr.isAvailable')
external JSBoolean _tinyIsAvailable();

@JS('MnemeTinyAsr.prepare')
external JSPromise<JSString> _tinyPrepare(
  JSString configJson,
  JSFunction? onProgress,
);

@JS('MnemeTinyAsr.setCallbacks')
external void _tinySetCallbacks(
  JSString sessionId,
  JSFunction onTranscript,
  JSFunction onError,
);

@JS('MnemeTinyAsr.begin')
external void _tinyBegin(JSString sessionId);

@JS('MnemeTinyAsr.feed')
external void _tinyFeed(JSString sessionId, JSFloat32Array pcm);

@JS('MnemeTinyAsr.getText')
external JSString _tinyGetText(JSString sessionId);

@JS('MnemeTinyAsr.finalize')
external JSPromise<JSString> _tinyFinalize(JSString sessionId);

@JS('MnemeTinyAsr.setContext')
external void _tinySetContext(JSString sessionId, JSString contextJson);

@JS('MnemeTinyAsr.dispose')
external void _tinyDispose(JSString sessionId);

/// Browser streaming transcription engine backed by either `sherpa-onnx` or
/// `tinyasr` WebAssembly running inside a dedicated Web Worker.
class TranscribeEngine {
  TranscribeEngine(
    this._modelPath, {
    // Web loads silero_vad.onnx directly in the worker.
    // ignore: avoid_unused_constructor_parameters
    String? vadModelPath,
    String? language,
    List<String> vocabulary = const [],
    String? contextTitle,
    String? contextText,
  }) : _languageOverride = language,
       _vocabulary = List<String>.unmodifiable(vocabulary),
       _contextTitle = contextTitle?.trim(),
       _contextText = contextText?.trim();

  final String _modelPath;
  final String? _languageOverride;
  List<String> _vocabulary;
  String? _contextTitle;
  String? _contextText;
  String? _sessionId;
  TinyAsrContextPayload? _lastPushedTinyContext;
  List<String>? _lastPushedSherpaVocabulary;
  var _active = false;
  var _disposed = false;

  /// Optional push callback invoked when the worker publishes an updated
  /// transcript snapshot while the take is active.
  void Function(String text)? onText;

  /// Optional push callback invoked when the worker reports an asynchronous
  /// error while the take is active.
  void Function(Object error)? onError;

  bool get _isTinyAsr => _modelPath.startsWith('tinyasr:');

  String get version => _isTinyAsr ? 'tinyasr-wasm' : 'sherpa-onnx-wasm';

  /// Updates boosted vocabulary phrases for both `tinyasr` and `sherpa-onnx`
  /// sessions.
  void setVocabulary(List<String> vocabulary) {
    _vocabulary = List<String>.unmodifiable(vocabulary);
    final id = _sessionId;
    if (id != null && !_disposed) {
      if (_isTinyAsr) {
        _pushTinyContext(id);
      } else {
        _pushSherpaVocabulary(id);
      }
    }
  }

  /// Updates expected-text context biasing for `tinyasr` sessions.
  void setContext({String? title, String? text}) {
    _contextTitle = title?.trim();
    _contextText = text?.trim();
    final id = _sessionId;
    if (_isTinyAsr && id != null && !_disposed) {
      _pushTinyContext(id);
    }
  }

  void _pushTinyContext(String sessionId) {
    final payload = resolveTinyAsrContext(
      title: _contextTitle,
      text: _contextText,
      vocabulary: _vocabulary,
    );
    if (payload == _lastPushedTinyContext) return;
    _lastPushedTinyContext = payload;
    _tinySetContext(sessionId.toJS, jsonEncode(payload.toJson()).toJS);
  }

  void _pushSherpaVocabulary(String sessionId) {
    final previous = _lastPushedSherpaVocabulary;
    if (previous != null && _stringListsEqual(previous, _vocabulary)) return;
    _lastPushedSherpaVocabulary = List<String>.unmodifiable(_vocabulary);
    _jsSetVocabulary(sessionId.toJS, jsonEncode(_vocabulary).toJS);
  }

  void _attachCallbacks(String sessionId) {
    final onTranscript = ((JSString text) {
      if (_active && !_disposed) onText?.call(text.toDart);
    }).toJS;
    final onWorkerError = ((JSString error) {
      if (_active && !_disposed) {
        onError?.call(TranscribeEngineException(error.toDart));
      }
    }).toJS;
    if (_isTinyAsr) {
      _tinySetCallbacks(sessionId.toJS, onTranscript, onWorkerError);
    } else {
      _jsSetCallbacks(sessionId.toJS, onTranscript, onWorkerError);
    }
  }

  static bool _stringListsEqual(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  String get _language {
    for (final prefix in const ['tinyasr:', 'sherpa-onnx:']) {
      if (_modelPath.startsWith(prefix)) {
        final lang = _modelPath.substring(prefix.length);
        if (lang.isNotEmpty) return lang;
      }
    }
    final override = _languageOverride;
    if (override != null && override.isNotEmpty) return override;
    return 'en';
  }

  /// Loads the selected WASM runtime and model files inside a Web Worker.
  Future<void> prepare({
    void Function(TranscribePrepareProgress progress)? onProgress,
  }) async {
    _requireLive();
    if (_sessionId != null) return;
    onProgress?.call(
      const TranscribePrepareProgress(
        stage: TranscribePrepareStage.downloading,
      ),
    );
    final jsProgress = onProgress == null
        ? null
        : ((JSString payload) {
            final map = jsonDecode(payload.toDart) as Map<String, dynamic>;
            final stage = map['stage'] == 'loading'
                ? TranscribePrepareStage.loading
                : TranscribePrepareStage.downloading;
            onProgress(
              TranscribePrepareProgress(
                stage: stage,
                receivedBytes: (map['receivedBytes'] as num?)?.toInt() ?? 0,
                totalBytes: (map['totalBytes'] as num?)?.toInt() ?? 0,
              ),
            );
          }).toJS;
    if (_isTinyAsr) {
      await _prepareTinyAsr(jsProgress);
      return;
    }
    if (!_jsIsAvailable().toDart) {
      throw const TranscribeEngineUnavailable(
        'sherpa-onnx WASM bridge is not loaded on this page',
      );
    }

    final modelsBase = resolveSherpaModelsBaseUrl();
    if (modelsBase == null) {
      throw const TranscribeEngineUnavailable(
        'Speech models URL is not configured (set '
        'MNEME_SHERPA_MODELS_BASE_URL or MNEME_CORPUS_BASE_URL)',
      );
    }

    final spec = webSherpaModelFor(_language);
    final modelDirUrl = modelsBase.resolve('${spec.id}/');
    final initialVocab = List<String>.unmodifiable(_vocabulary);
    final config = {
      'wasmBaseUrl': resolveSherpaWasmBaseUrl().toString(),
      'modelId': spec.id,
      'language': spec.language,
      'mode': spec.mode,
      'modelType': spec.modelType,
      'featureDim': spec.featureDim,
      'vocabulary': initialVocab,
      'vad': RecitationVadConfig.defaults.toJson(),
      'offline': RecitationOfflineConfig.defaults.toJson(),
      if (spec.mode == 'offline')
        'vadModelUrl': modelsBase.resolve('silero_vad.onnx').toString(),
      'encoderUrl': modelDirUrl.resolve(spec.encoder).toString(),
      'decoderUrl': modelDirUrl.resolve(spec.decoder).toString(),
      'joinerUrl': modelDirUrl.resolve(spec.joiner).toString(),
      'tokensUrl': modelDirUrl.resolve(spec.tokens).toString(),
    };

    try {
      final id = (await _jsPrepare(
        jsonEncode(config).toJS,
        jsProgress,
      ).toDart).toDart;
      if (_disposed) {
        _jsDispose(id.toJS);
        throw const TranscribeEngineException('engine is disposed');
      }
      _sessionId = id;
      _lastPushedSherpaVocabulary = initialVocab;
      _attachCallbacks(id);
      _pushSherpaVocabulary(id);
    } on TranscribeEngineException {
      rethrow;
    } on Object catch (error) {
      throw TranscribeEngineException(
        'cannot initialize sherpa-onnx WASM (${spec.id}): $error',
      );
    }
  }

  Future<void> _prepareTinyAsr(JSFunction? jsProgress) async {
    if (!_tinyIsAvailable().toDart) {
      throw const TranscribeEngineUnavailable(
        'tinyasr WASM bridge is not loaded on this page',
      );
    }

    final initialContext = resolveTinyAsrContext(
      title: _contextTitle,
      text: _contextText,
      vocabulary: _vocabulary,
    );
    final config = {
      'wasmBaseUrl': resolveTinyAsrWasmBaseUrl().toString(),
      'modelId': tinyAsrEnRuUkModel.id,
      'modelUrl': tinyAsrEnRuUkModel.url,
      'vadUrl': tinyAsrVadModel.url,
      'language': _language,
      'context': initialContext.toJson(),
      'contextTitle': initialContext.title,
      'contextText': initialContext.description,
    };

    try {
      final id = (await _tinyPrepare(
        jsonEncode(config).toJS,
        jsProgress,
      ).toDart).toDart;
      if (_disposed) {
        _tinyDispose(id.toJS);
        throw const TranscribeEngineException('engine is disposed');
      }
      _sessionId = id;
      _lastPushedTinyContext = initialContext;
      _attachCallbacks(id);
      _pushTinyContext(id);
    } on TranscribeEngineException {
      rethrow;
    } on Object catch (error) {
      throw TranscribeEngineException(
        'cannot initialize tinyasr WASM (${tinyAsrEnRuUkModel.id}): $error',
      );
    }
  }

  void begin() {
    _requireLive();
    final id = _sessionId;
    if (id == null) {
      throw TranscribeEngineException(
        _isTinyAsr
            ? 'tinyasr WASM session not prepared'
            : 'sherpa-onnx WASM session not prepared',
      );
    }
    if (_isTinyAsr) {
      _tinyBegin(id.toJS);
    } else {
      _jsBegin(id.toJS);
    }
    _active = true;
  }

  void feed(Float32List pcm) {
    _requireLive();
    final id = _sessionId;
    if (!_active || id == null || pcm.isEmpty) return;
    if (_isTinyAsr) {
      _tinyFeed(id.toJS, pcm.toJS);
    } else {
      _jsFeed(id.toJS, pcm.toJS);
    }
  }

  String text() {
    _requireLive();
    final id = _sessionId;
    if (!_active || id == null) return '';
    return _isTinyAsr
        ? _tinyGetText(id.toJS).toDart
        : _jsGetText(id.toJS).toDart;
  }

  Future<String> finalize() async {
    _requireLive();
    final id = _sessionId;
    if (!_active || id == null) return '';
    _active = false;
    try {
      return _isTinyAsr
          ? (await _tinyFinalize(id.toJS).toDart).toDart
          : (await _jsFinalize(id.toJS).toDart).toDart;
    } on Object catch (error) {
      throw TranscribeEngineException(
        _isTinyAsr
            ? 'cannot finalize tinyasr stream: $error'
            : 'cannot finalize sherpa-onnx stream: $error',
      );
    }
  }

  void dispose() {
    onText = null;
    onError = null;
    if (_disposed) return;
    _disposed = true;
    _active = false;
    final id = _sessionId;
    _sessionId = null;
    if (id != null) {
      if (_isTinyAsr) {
        _tinyDispose(id.toJS);
      } else {
        _jsDispose(id.toJS);
      }
    }
  }

  void _requireLive() {
    if (_disposed) {
      throw const TranscribeEngineException('engine is disposed');
    }
  }
}
