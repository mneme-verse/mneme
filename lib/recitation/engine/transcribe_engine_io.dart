import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;
import 'dart:isolate';
import 'dart:typed_data';

import 'package:mneme/recitation/engine/recitation_engine_config.dart';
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

/// Runs offline transcription for [session] on a one-shot worker isolate so UI
/// frames stay responsive during `transcribe_run`.
///
/// [libraryPath] is optional for tests running against a compiled C stub;
/// production leaves it null to open the bundled `libtranscribe.so`.
Future<String> runOfflineInIsolate(
  ffi.Pointer<ffi.Void> session,
  Float32List pcm, {
  String? libraryPath,
  List<String> vocabulary = const [],
  String? language,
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
    final status = bindings.run(
      ptr,
      samples,
      vocabulary: terms,
      language: language,
    );
    if (status != TranscribeBindings.statusOk) {
      throw TranscribeEngineException(
        'cannot transcribe audio: ${bindings.statusString(status)}',
      );
    }
    return bindings.fullText(ptr);
  });
}

/// Long-lived worker isolate for offline `transcribe_run` calls.
///
/// Reuses one isolate and one loaded `DynamicLibrary` handle across an entire
/// recitation take so multi-stanza readings avoid per-segment isolate spawn
/// overhead.
class OfflineTranscribeWorker {
  OfflineTranscribeWorker._(this._isolate, this._requests, this._responses) {
    _responseSub = _responses.listen((message) {
      final pending = _pending;
      if (pending == null) return;
      _pending = null;
      if (message is String) {
        pending.complete(message);
      } else if (message is (String, String)) {
        pending.completeError(TranscribeEngineException(message.$2));
      }
    });
  }

  final Isolate _isolate;
  final SendPort _requests;
  final ReceivePort _responses;
  late final StreamSubscription<Object?> _responseSub;
  Completer<String>? _pending;
  var _closed = false;

  /// Spawns a worker isolate bound to [libraryPath] (or the bundled
  /// `libtranscribe.so` when null).
  static Future<OfflineTranscribeWorker> spawn({String? libraryPath}) async {
    final readyPort = ReceivePort();
    final isolate = await Isolate.spawn(
      _entryPoint,
      (readyPort.sendPort, libraryPath),
    );
    final responsePort = ReceivePort();
    final requestPort = await readyPort.first as SendPort;
    readyPort.close();
    requestPort.send(responsePort.sendPort);
    return OfflineTranscribeWorker._(isolate, requestPort, responsePort);
  }

  /// Runs one serialized offline transcription request on the worker isolate.
  Future<String> run(
    ffi.Pointer<ffi.Void> session,
    Float32List pcm, {
    List<String> vocabulary = const [],
    String? language,
  }) {
    if (_closed) {
      return Future<String>.error(
        const TranscribeEngineException('offline worker is closed'),
      );
    }
    final completer = Completer<String>();
    _pending = completer;
    _requests.send((
      session.address,
      TransferableTypedData.fromList([pcm]),
      List<String>.unmodifiable(vocabulary),
      language,
    ));
    return completer.future;
  }

  /// Stops the worker isolate and releases its receive port. Idempotent.
  void close() {
    if (_closed) return;
    _closed = true;
    final pending = _pending;
    _pending = null;
    if (pending != null && !pending.isCompleted) {
      pending.completeError(
        const TranscribeEngineException('offline worker closed'),
      );
    }
    _requests.send(null);
    unawaited(_responseSub.cancel());
    _responses.close();
    _isolate.kill(priority: Isolate.immediate);
  }

  static void _entryPoint((SendPort, String?) init) {
    final (readyPort, libraryPath) = init;
    final inbox = ReceivePort();
    readyPort.send(inbox.sendPort);
    SendPort? replyPort;
    TranscribeBindings? bindings;
    inbox.listen((message) {
      if (replyPort == null && message is SendPort) {
        replyPort = message;
        return;
      }
      // coverage:ignore-start
      if (message == null) {
        inbox.close();
        return;
      }
      // coverage:ignore-end
      final out = replyPort;
      if (out == null ||
          message is! (int, TransferableTypedData, List<String>, String?)) {
        return;
      }
      try {
        bindings ??= libraryPath == null
            ? TranscribeBindings()
            : TranscribeBindings.fromLibrary(
                ffi.DynamicLibrary.open(libraryPath),
              );
        final (address, transferred, terms, language) = message;
        final samples = transferred.materialize().asFloat32List();
        final ptr = ffi.Pointer<ffi.Void>.fromAddress(address);
        final status = bindings!.run(
          ptr,
          samples,
          vocabulary: terms,
          language: language,
        );
        if (status != TranscribeBindings.statusOk) {
          out.send((
            'error',
            'cannot transcribe audio: ${bindings!.statusString(status)}',
          ));
          return;
        }
        out.send(bindings!.fullText(ptr));
      } on Object catch (error) {
        out.send(('error', '$error'));
      }
    });
  }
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
  /// runs offline inference on a persistent worker isolate via
  /// [OfflineTranscribeWorker].
  /// [vadModelPath] optionally points to a `transcribe.cpp` VAD GGUF model
  /// (such as Silero VAD v6.2); when present and loadable, offline-only
  /// models use native neural VAD probabilities, falling back to adaptive
  /// energy detection otherwise. [vad] overrides the detector in tests.
  /// [vocabulary] optionally supplies reference-text terms for model-side
  /// phrase boosting during offline `transcribe_run` calls.
  /// [nThreads] optionally overrides CPU thread count; production defaults
  /// to `Platform.numberOfProcessors.clamp(1, 4)` to avoid Android big.LITTLE
  /// barrier contention.
  TranscribeEngine(
    String modelPath, {
    String? vadModelPath,
    String? language,
    int? nThreads,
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
       _language = (language == null || language.trim().isEmpty)
           ? null
           : language.trim(),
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
        language: _language,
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
    final resolvedThreads =
        nThreads ??
        (open == null
            // coverage:ignore-start
            ? Platform.numberOfProcessors.clamp(1, 4)
            // coverage:ignore-end
            : null);
    final (status, session) = _bindings.openSession(
      modelPath,
      nThreads: resolvedThreads,
    );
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
  final String? _language;
  List<String> _vocabulary;
  late final TinyAsrEngine? _tinyAsr;
  late final VoiceActivityDetector _vad;
  late final TranscribeBindings _bindings;
  late final ffi.Pointer<ffi.Void> _session;
  ffi.Pointer<ffi.Void> _vadModel = ffi.nullptr;
  ffi.Pointer<ffi.Void> _vadSession = ffi.nullptr;
  OfflineTranscribeWorker? _offlineWorker;
  Future<OfflineTranscribeWorker>? _offlineWorkerInit;

  /// Maximum pre-locate unboosted segments retained for one-shot re-decoding
  /// after vocabulary arrives (~45 s / < 3 MB RAM cap for O(1) memory).
  static const int maxUnboostedSegments =
      RecitationOfflineConfig.defaultMaxUnboostedSegments;

  /// Maximum total PCM samples retained across pre-locate unboosted segments.
  static const int maxUnboostedSamples =
      RecitationOfflineConfig.defaultMaxUnboostedSamples;

  /// Optional push callback invoked when background offline decoding or
  /// post-locate re-decoding updates the transcript snapshot.
  void Function(String text)? onText;

  /// Optional push callback invoked when a background offline job fails while
  /// the take is still active.
  void Function(Object error)? onError;

  final List<String> _committedSegments = [];
  final List<(int slotIndex, Float32List pcm)> _unboostedSegments = [];
  var _unboostedSamples = 0;
  var _takeEpoch = 0;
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
    _takeEpoch++;
    _committedSegments.clear();
    _clearUnboostedBuffer();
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
    if (_buffered) return _joinCommittedSegments();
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
      _clearUnboostedBuffer();
      final tail = _vad.flush();
      if (tail != null && tail.isNotEmpty) {
        _enqueueOfflineSegment(tail, isFinal: true);
      }
      await _offlineQueue;
      final error = _offlineError;
      _offlineError = null;
      final result = _joinCommittedSegments();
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

  String _joinCommittedSegments() {
    final buffer = StringBuffer();
    for (final segment in _committedSegments) {
      if (segment.isEmpty) continue;
      if (buffer.isNotEmpty) buffer.write(' ');
      buffer.write(segment);
    }
    return buffer.toString();
  }

  void _clearUnboostedBuffer() {
    _unboostedSegments.clear();
    _unboostedSamples = 0;
  }

  void _enqueueJob(Future<void> Function() work) {
    _inFlightJobs++;
    final previous = _offlineQueue;
    final job = _inFlightJobs == 1 ? work() : previous.then((_) => work());
    _offlineQueue = job
        .catchError((Object error, StackTrace stack) {
          _offlineError ??= (error, stack);
          if (_active && !_disposed) onError?.call(error);
        })
        .whenComplete(() {
          _inFlightJobs--;
          if (_inFlightJobs == 0 && _disposePending) {
            _freeSession();
          }
        });
  }

  void _enqueueOfflineSegment(Float32List segment, {bool isFinal = false}) {
    final epoch = _takeEpoch;
    final slotIndex = _committedSegments.length;
    _committedSegments.add('');
    if (_vocabulary.isEmpty &&
        !isFinal &&
        _unboostedSegments.length < maxUnboostedSegments &&
        _unboostedSamples + segment.length <= maxUnboostedSamples) {
      _unboostedSegments.add((slotIndex, segment));
      _unboostedSamples += segment.length;
    }
    _enqueueJob(() async {
      if (_disposed && !isFinal) return;
      if (epoch != _takeEpoch) return;
      final text = await _transcribeOfflineSegment(segment);
      if (epoch != _takeEpoch || slotIndex >= _committedSegments.length) return;
      _committedSegments[slotIndex] = text.trim();
      if (_active && !_disposed) onText?.call(_joinCommittedSegments());
    });
  }

  /// Updates reference-text vocabulary terms used for phrase boosting on
  /// subsequent offline utterances.
  ///
  /// When non-empty vocabulary arrives for the first time mid-take during
  /// free recitation, re-decodes the capped initial unboosted segments once
  /// in-place and immediately releases their retained PCM buffers.
  void setVocabulary(List<String> vocabulary) {
    final tinyAsr = _tinyAsr;
    if (tinyAsr != null) {
      tinyAsr.setVocabulary(vocabulary);
      return;
    }
    final wasEmpty = _vocabulary.isEmpty;
    _vocabulary = List<String>.unmodifiable(vocabulary);
    if (wasEmpty &&
        _vocabulary.isNotEmpty &&
        _active &&
        _buffered &&
        _unboostedSegments.isNotEmpty) {
      final epoch = _takeEpoch;
      final toRedecode = List<(int, Float32List)>.of(_unboostedSegments);
      _clearUnboostedBuffer();
      _enqueueJob(() async {
        for (final (slotIndex, pcm) in toRedecode) {
          if (_disposed || epoch != _takeEpoch) return;
          final text = await _transcribeOfflineSegment(pcm);
          if (epoch != _takeEpoch || slotIndex >= _committedSegments.length) {
            return;
          }
          _committedSegments[slotIndex] = text.trim();
          if (_active && !_disposed) onText?.call(_joinCommittedSegments());
        }
      });
    }
  }

  /// Updates raw expected-text context biasing for `tinyasr` full-context
  /// re-decodes. No-op for `transcribe.cpp` models.
  void setContext({String? title, String? text}) {
    _tinyAsr?.setContext(title: title, text: text);
  }

  // Production-only native library path; OfflineTranscribeWorker is covered
  // directly in transcribe_bindings_test.dart.
  // coverage:ignore-start
  Future<OfflineTranscribeWorker> _ensureOfflineWorker() async {
    final existing = _offlineWorker;
    if (existing != null) return existing;
    final pending = _offlineWorkerInit ??= OfflineTranscribeWorker.spawn();
    final worker = await pending;
    _offlineWorker = worker;
    return worker;
  }

  Future<String> _runInOfflineWorker(Float32List segment) async {
    final worker = await _ensureOfflineWorker();
    return worker.run(
      _session,
      segment,
      vocabulary: _vocabulary,
      language: _language,
    );
  }
  // coverage:ignore-end

  Future<String> _transcribeOfflineSegment(Float32List segment) async {
    final override = _runOfflineOverride;
    if (override != null) {
      return override(_session, segment);
    }
    if (_useIsolateOffline) {
      // coverage:ignore-start
      return _runInOfflineWorker(segment);
      // coverage:ignore-end
    }
    final status = _bindings.run(
      _session,
      segment,
      vocabulary: _vocabulary,
      language: _language,
    );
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
    onText = null;
    onError = null;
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
    _clearUnboostedBuffer();
    if (_inFlightJobs > 0) {
      _disposePending = true;
      return;
    }
    _committedSegments.clear();
    _freeSession();
  }

  void _freeSession() {
    _disposePending = false;
    _offlineWorker?.close();
    _offlineWorker = null;
    _offlineWorkerInit = null;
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
