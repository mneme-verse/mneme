// coverage:ignore-file
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:mneme/recitation/engine/transcribe_exceptions.dart';
import 'package:mneme/resources/web_config.dart';

export 'package:mneme/recitation/engine/transcribe_exceptions.dart';

@JS('MnemeSherpaAsr.isAvailable')
external JSBoolean _jsIsAvailable();

@JS('MnemeSherpaAsr.prepare')
external JSPromise<JSString> _jsPrepare(JSString configJson);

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

/// Browser streaming transcription engine backed by `sherpa-onnx` WebAssembly
/// running inside a dedicated Web Worker.
class TranscribeEngine {
  TranscribeEngine(
    this._modelPath, {
    // Web loads silero_vad.onnx directly from R2 in the worker.
    // ignore: avoid_unused_constructor_parameters
    String? vadModelPath,
    // Web encodes language in _modelPath (`sherpa-onnx:<lang>`).
    // ignore: avoid_unused_constructor_parameters
    String? language,
    // Phrase boosting is native-only; kept for constructor parity.
    // ignore: avoid_unused_constructor_parameters
    List<String> vocabulary = const [],
    // Context biasing is native-only; kept for constructor parity.
    // ignore: avoid_unused_constructor_parameters
    String? contextTitle,
    // Context biasing is native-only; kept for constructor parity.
    // ignore: avoid_unused_constructor_parameters
    String? contextText,
  });

  final String _modelPath;
  String? _sessionId;
  var _active = false;
  var _disposed = false;

  String get version => 'sherpa-onnx-wasm';

  /// No-op on web (phrase boosting is native-only for now).
  void setVocabulary(List<String> vocabulary) {}

  /// No-op on web (context biasing is native-only for now).
  void setContext({String? title, String? text}) {}

  String get _language {
    if (_modelPath.startsWith('sherpa-onnx:')) {
      final lang = _modelPath.substring('sherpa-onnx:'.length);
      if (lang.isNotEmpty) return lang;
    }
    return 'en';
  }

  /// Loads the `sherpa-onnx` WASM runtime and streaming ONNX model files
  /// (cached in browser Cache Storage from Cloudflare R2) inside a Web Worker.
  Future<void> prepare() async {
    _requireLive();
    if (_sessionId != null) return;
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
    final config = {
      'wasmBaseUrl': resolveSherpaWasmBaseUrl().toString(),
      'modelId': spec.id,
      'language': spec.language,
      'mode': spec.mode,
      'modelType': spec.modelType,
      'featureDim': spec.featureDim,
      if (spec.mode == 'offline')
        'vadModelUrl': modelsBase.resolve('silero_vad.onnx').toString(),
      'encoderUrl': modelDirUrl.resolve(spec.encoder).toString(),
      'decoderUrl': modelDirUrl.resolve(spec.decoder).toString(),
      'joinerUrl': modelDirUrl.resolve(spec.joiner).toString(),
      'tokensUrl': modelDirUrl.resolve(spec.tokens).toString(),
    };

    try {
      final id = (await _jsPrepare(jsonEncode(config).toJS).toDart).toDart;
      if (_disposed) {
        _jsDispose(id.toJS);
        throw const TranscribeEngineException('engine is disposed');
      }
      _sessionId = id;
    } on TranscribeEngineException {
      rethrow;
    } on Object catch (error) {
      throw TranscribeEngineException(
        'cannot initialize sherpa-onnx WASM (${spec.id}): $error',
      );
    }
  }

  void begin() {
    _requireLive();
    final id = _sessionId;
    if (id == null) {
      throw const TranscribeEngineException(
        'sherpa-onnx WASM session not prepared',
      );
    }
    _jsBegin(id.toJS);
    _active = true;
  }

  void feed(Float32List pcm) {
    _requireLive();
    final id = _sessionId;
    if (!_active || id == null || pcm.isEmpty) return;
    _jsFeed(id.toJS, pcm.toJS);
  }

  String text() {
    _requireLive();
    final id = _sessionId;
    if (!_active || id == null) return '';
    return _jsGetText(id.toJS).toDart;
  }

  Future<String> finalize() async {
    _requireLive();
    final id = _sessionId;
    if (!_active || id == null) return '';
    _active = false;
    try {
      return (await _jsFinalize(id.toJS).toDart).toDart;
    } on Object catch (error) {
      throw TranscribeEngineException(
        'cannot finalize sherpa-onnx stream: $error',
      );
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _active = false;
    final id = _sessionId;
    _sessionId = null;
    if (id != null) {
      _jsDispose(id.toJS);
    }
  }

  void _requireLive() {
    if (_disposed) {
      throw const TranscribeEngineException('engine is disposed');
    }
  }
}
