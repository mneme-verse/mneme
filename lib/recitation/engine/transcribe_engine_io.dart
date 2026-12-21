import 'dart:ffi' as ffi;
import 'dart:isolate';
import 'dart:typed_data';

import 'package:mneme/recitation/engine/tinyasr_bindings.dart';
import 'package:mneme/recitation/engine/tinyasr_engine.dart';
import 'package:mneme/recitation/engine/transcribe_bindings.dart';
import 'package:mneme/recitation/engine/transcribe_exceptions.dart';
import 'package:mneme/recitation/engine/transcribe_progress.dart';
import 'package:mneme/recitation/engine/voice_activity_detector.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:path/path.dart' as p;

export 'package:mneme/recitation/engine/transcribe_exceptions.dart';
export 'package:mneme/recitation/engine/transcribe_progress.dart';

/// Returns true when [modelPath] refers to a `tinyasr` model file.
bool isTinyAsrModelPath(String modelPath) {
  final base = p.basename(modelPath);
  return isTinyAsrModelId(base) ||
      base.endsWith('.tzf') ||
      base.endsWith('.tzf.gz');
}

/// Runs offline transcription for [session] on a worker isolate so UI
/// frames stay responsive during `transcribe_run`.
///
/// [libraryPath] is optional for tests running against a compiled C stub;
/// production leaves it null to open the bundled `libtranscribe.so`.
Future<String> runOfflineInIsolate(
  ffi.Pointer<ffi.Void> session,
  Float32List pcm, {
  String? libraryPath,
  List<String> vocabulary = const [],
}) {
  final address = session.address;
  final transferred = TransferableTypedData.fromList([pcm]);
  final terms = List<String>.unmodifiable(vocabulary);
  return Isolate.run(() {
    final bindings = libraryPath == null
        ? TranscribeBindings()
        : TranscribeBindings.fromLibrary(ffi.DynamicLibrary.open(libraryPath));
    final samples = transferred.materialize().asFloat32List();
    final ptr = ffi.Pointer<ffi.Void>.fromAddress(address);
    final status = bindings.run(ptr, samples, vocabulary: terms);
    if (status != TranscribeBindings.statusOk) {
      throw TranscribeEngineException(
        'cannot transcribe audio: ${bindings.statusString(status)}',
      );
    }
    return bindings.fullText(ptr);
  });
}

/// One transcription session over a model file.
///
/// Sessions are single-threaded and cheap to describe but hold native
/// memory: always [dispose] them. All fallible native calls throw
/// [TranscribeEngineException] with the upstream status text; a missing
/// library throws [TranscribeEngineUnavailable] instead of crashing.
class TranscribeEngine {
  /// Opens [modelPath] and starts a session. [open] injects the bindings
  /// constructor (tests pass fakes without native code). [runOffline]
  /// overrides how offline-only models run `transcribe_run`; production
  /// runs offline inference on a worker isolate via [runOfflineInIsolate].
  /// [vadModelPath] optionally points to a `transcribe.cpp` VAD GGUF model
  /// (such as Silero VAD v6.2); when present and loadable, offline-only
  /// models use native neural VAD probabilities, falling back to adaptive
  /// energy detection otherwise. [vad] overrides the detector in tests.
  /// [vocabulary] optionally supplies reference-text terms for model-side
  /// phrase boosting during offline `transcribe_run` calls.
  TranscribeEngine(
    String modelPath, {
    String? vadModelPath,
    String? language,
    List<String> vocabulary = const [],
    String? contextTitle,
    String? contextText,
    TranscribeBindings Function()? open,
    TinyAsrBindings Function()? openTinyAsr,
    Future<String> Function(ffi.Pointer<ffi.Void> session, Float32List pcm)?
    runOffline,
    VoiceActivityDetector? vad,
  }) : _open = open ?? TranscribeBindings.new,
       _runOfflineOverride = runOffline,
       _useIsolateOffline = runOffline == null && open == null,
       _vocabulary = List<String>.unmodifiable(vocabulary) {
    if (open == null &&
        runOffline == null &&
        (openTinyAsr != null || isTinyAsrModelPath(modelPath))) {
      if (vadModelPath == null || vadModelPath.isEmpty) {
        throw const TranscribeEngineException(
          'tinyasr requires a Silero VAD model path',
        );
      }
      _tinyAsr = TinyAsrEngine(
        modelPath,
        vadModelPath: vadModelPath,
        language: language,
        vocabulary: _vocabulary,
        contextTitle: contextTitle,
        contextText: contextText,
        open: openTinyAsr,
      );
      return;
    }
    _tinyAsr = null;
    try {
      _bindings = _open();
      // A missing native library reports as ArgumentError; catch it here
      // so it becomes unavailability instead of a crash.
      // ignore: avoid_catching_errors
    } on ArgumentError catch (e) {
      throw TranscribeEngineUnavailable('${e.message}');
    }
    final (status, session) = _bindings.openSession(modelPath);
    if (status != TranscribeBindings.statusOk || session == ffi.nullptr) {
      final detail = _describe(status);
      _bindings.freeSession(session);
      throw TranscribeEngineException(
        'cannot open model "$modelPath": $detail',
      );
    }
    _session = session;
    _vad = vad ?? _initVad(vadModelPath);
  }

  final TranscribeBindings Function() _open;
  final Future<String> Function(ffi.Pointer<ffi.Void> session, Float32List pcm)?
  _runOfflineOverride;
  final bool _useIsolateOffline;
  List<String> _vocabulary;
  late final TinyAsrEngine? _tinyAsr;
  late final VoiceActivityDetector _vad;
  late final TranscribeBindings _bindings;
  late final ffi.Pointer<ffi.Void> _session;
  ffi.Pointer<ffi.Void> _vadModel = ffi.nullptr;
  ffi.Pointer<ffi.Void> _vadSession = ffi.nullptr;
  final List<String> _committedSegments = [];
  Future<void> _offlineQueue = Future<void>.value();
  var _inFlightJobs = 0;
  (Object, StackTrace)? _offlineError;
  var _active = false;
  var _buffered = false;
  var _disposePending = false;
  var _disposed = false;

  VoiceActivityDetector _initVad(String? vadModelPath) {
    if (vadModelPath == null || vadModelPath.isEmpty) {
      return VoiceActivityDetector();
    }
    final (status, model, session) = _bindings.openVadSession(vadModelPath);
    if (status != TranscribeBindings.statusOk || session == ffi.nullptr) {
      return VoiceActivityDetector();
    }
    _vadModel = model;
    _vadSession = session;
    return VoiceActivityDetector(
      scoreFrame: (frame) {
        final (feedStatus, probs) = _bindings.vadStreamFeed(session, frame);
        if (feedStatus != TranscribeBindings.statusOk || probs.isEmpty) {
          return 0;
        }
        return probs.last;
      },
      onReset: () => _bindings.vadStreamReset(session),
    );
  }

  /// Library version, for diagnostics.
  String get version => _tinyAsr?.version ?? _bindings.version();

  /// Prepares asynchronous runtime assets before streaming begins.
  /// Native FFI sessions are ready at construction time.
  Future<void> prepare({
    void Function(TranscribePrepareProgress progress)? onProgress,
  }) async {
    final tinyAsr = _tinyAsr;
    if (tinyAsr != null) {
      onProgress?.call(
        const TranscribePrepareProgress(stage: TranscribePrepareStage.loading),
      );
      await tinyAsr.prepare();
    }
  }

  /// Begins a transcription run with library defaults.
  ///
  /// Streaming models start a native stream; offline-only models (where
  /// `transcribe_stream_begin` returns `TRANSCRIBE_ERR_NOT_IMPLEMENTED`)
  /// segment speech via [_vad] and transcribe utterances incrementally in the
  /// background, flushing any remaining speech on [finalize].
  void begin() {
    final tinyAsr = _tinyAsr;
    if (tinyAsr != null) {
      tinyAsr.begin();
      return;
    }
    _requireLive();
    final status = _bindings.streamBegin(_session);
    if (status == TranscribeBindings.statusOk) {
      _buffered = false;
    } else if (status == TranscribeBindings.statusNotImplemented) {
      _buffered = true;
    } else {
      throw TranscribeEngineException(
        'cannot begin stream: ${_describe(status)}',
      );
    }
    _vad.reset();
    _committedSegments.clear();
    _offlineError = null;
    _active = true;
  }

  /// Feeds 16 kHz mono float32 PCM. Empty input is a no-op.
  void feed(Float32List pcm) {
    final tinyAsr = _tinyAsr;
    if (tinyAsr != null) {
      tinyAsr.feed(pcm);
      return;
    }
    _requireLive();
    if (!_active || pcm.isEmpty) return;
    if (_buffered) {
      final pendingError = _offlineError;
      if (pendingError != null) {
        _offlineError = null;
        Error.throwWithStackTrace(pendingError.$1, pendingError.$2);
      }
      _vad.accept(pcm).forEach(_enqueueOfflineSegment);
      return;
    }
    final status = _bindings.streamFeed(_session, pcm);
    if (status != TranscribeBindings.statusOk) {
      throw TranscribeEngineException(
        'cannot feed stream: ${_describe(status)}',
      );
    }
  }

  /// Current authoritative transcript snapshot.
  ///
  /// For offline-only models, returns all VAD-segmented utterances decoded so
  /// far during the take.
  String text() {
    final tinyAsr = _tinyAsr;
    if (tinyAsr != null) {
      return tinyAsr.text();
    }
    _requireLive();
    if (!_active) return '';
    if (_buffered) return _committedSegments.join(' ');
    return _bindings.streamText(_session);
  }

  /// Ends input, flushes remaining text, and returns the final transcript.
  ///
  /// Offline-only models flush any in-progress speech segment and await the
  /// serialized worker queue so stopping a recording does not stall rendering.
  Future<String> finalize() async {
    final tinyAsr = _tinyAsr;
    if (tinyAsr != null) {
      return tinyAsr.finalize();
    }
    _requireLive();
    if (!_active) return '';
    _active = false;
    if (_buffered) {
      _buffered = false;
      final tail = _vad.flush();
      if (tail != null && tail.isNotEmpty) {
        _enqueueOfflineSegment(tail, isFinal: true);
      }
      await _offlineQueue;
      final error = _offlineError;
      _offlineError = null;
      final result = _committedSegments.join(' ');
      _committedSegments.clear();
      if (error != null) Error.throwWithStackTrace(error.$1, error.$2);
      return result;
    }
    final status = _bindings.streamFinalize(_session);
    if (status != TranscribeBindings.statusOk) {
      throw TranscribeEngineException(
        'cannot finalize stream: ${_describe(status)}',
      );
    }
    return _bindings.streamText(_session);
  }

  void _enqueueOfflineSegment(Float32List segment, {bool isFinal = false}) {
    _inFlightJobs++;
    final previous = _offlineQueue;
    Future<void> run() async {
      if (_disposed && !isFinal) return;
      final text = await _transcribeOfflineSegment(segment);
      final trimmed = text.trim();
      if (trimmed.isNotEmpty) {
        _committedSegments.add(trimmed);
      }
    }

    final job = _inFlightJobs == 1 ? run() : previous.then((_) => run());
    _offlineQueue = job
        .catchError((Object error, StackTrace stack) {
          _offlineError ??= (error, stack);
        })
        .whenComplete(() {
          _inFlightJobs--;
          if (_inFlightJobs == 0 && _disposePending) {
            _freeSession();
          }
        });
  }

  /// Updates reference-text vocabulary terms used for phrase boosting on
  /// subsequent offline utterances.
  void setVocabulary(List<String> vocabulary) {
    final tinyAsr = _tinyAsr;
    if (tinyAsr != null) {
      tinyAsr.setVocabulary(vocabulary);
      return;
    }
    _vocabulary = List<String>.unmodifiable(vocabulary);
  }

  /// Updates raw expected-text context biasing for `tinyasr` full-context
  /// re-decodes. No-op for `transcribe.cpp` models.
  void setContext({String? title, String? text}) {
    _tinyAsr?.setContext(title: title, text: text);
  }

  Future<String> _transcribeOfflineSegment(Float32List segment) async {
    final override = _runOfflineOverride;
    if (override != null) {
      return override(_session, segment);
    }
    if (_useIsolateOffline) {
      // Production-only native library path; runOfflineInIsolate is covered
      // directly in transcribe_bindings_test.dart.
      // coverage:ignore-start
      return runOfflineInIsolate(_session, segment, vocabulary: _vocabulary);
      // coverage:ignore-end
    }
    final status = _bindings.run(_session, segment, vocabulary: _vocabulary);
    if (status != TranscribeBindings.statusOk) {
      throw TranscribeEngineException(
        'cannot transcribe audio: ${_describe(status)}',
      );
    }
    return _bindings.fullText(_session);
  }

  /// Frees the session and its owned model. Idempotent.
  ///
  /// If an offline inference call is still running on a worker isolate,
  /// defers native teardown until that call completes.
  void dispose() {
    final tinyAsr = _tinyAsr;
    if (tinyAsr != null) {
      tinyAsr.dispose();
      return;
    }
    if (_disposed) return;
    _disposed = true;
    _active = false;
    _buffered = false;
    _vad.reset();
    _committedSegments.clear();
    if (_inFlightJobs > 0) {
      _disposePending = true;
      return;
    }
    _freeSession();
  }

  void _freeSession() {
    _disposePending = false;
    if (_vadSession != ffi.nullptr || _vadModel != ffi.nullptr) {
      _bindings.freeVadSession(_vadModel, _vadSession);
      _vadSession = ffi.nullptr;
      _vadModel = ffi.nullptr;
    }
    _bindings.freeSession(_session);
  }

  void _requireLive() {
    if (_disposed) {
      throw const TranscribeEngineException('engine is disposed');
    }
  }

  String _describe(int status) {
    try {
      return _bindings.statusString(status);
    } on Object {
      return 'status $status';
    }
  }
}
