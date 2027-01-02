import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;
import 'dart:isolate';
import 'dart:typed_data';

import 'package:mneme/recitation/engine/recitation_engine_config.dart';
import 'package:mneme/recitation/engine/transcribe_bindings.dart';
import 'package:mneme/recitation/engine/transcribe_exceptions.dart';
import 'package:mneme/recitation/engine/transcribe_progress.dart';
import 'package:mneme/recitation/engine/voice_activity_detector.dart';

export 'package:mneme/recitation/engine/timed_transcript.dart';
export 'package:mneme/recitation/engine/transcribe_exceptions.dart';
export 'package:mneme/recitation/engine/transcribe_progress.dart';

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

/// Long-lived worker isolate for offline `transcribe_run` and native streaming
/// (`transcribe_stream_feed`, `transcribe_stream_set_vocabulary`,
/// `transcribe_stream_finalize`) calls.
///
/// Reuses one isolate and one loaded `DynamicLibrary` handle across an entire
/// recitation take so inference and vocabulary graph rebuilds never block the
/// UI or microphone capture isolate.
class OfflineTranscribeWorker {
  OfflineTranscribeWorker._(this._isolate, this._requests, this._responses) {
    _responseSub = _responses.listen((message) {
      final pending = _pending;
      if (pending == null) return;
      _pending = null;
      if (message case ('error', final String error)) {
        pending.completeError(TranscribeEngineException(error));
      } else {
        pending.complete(message);
      }
    });
  }

  final Isolate _isolate;
  final SendPort _requests;
  final ReceivePort _responses;
  late final StreamSubscription<Object?> _responseSub;
  Completer<Object?>? _pending;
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

  Future<Object?> _sendRaw(Object request) {
    if (_closed) {
      return Future<Object?>.error(
        const TranscribeEngineException('offline worker is closed'),
      );
    }
    final completer = Completer<Object?>();
    _pending = completer;
    _requests.send(request);
    return completer.future;
  }

  Future<String> _send(Object request) async =>
      (await _sendRaw(request))! as String;

  static TimedTranscript _decodeTimed(Object? message) {
    if (message case (final String text, final List<Object?> rawTokens)) {
      return TimedTranscript(
        text: text,
        tokens: [
          for (final item in rawTokens)
            if (item case (final String t, final int t0, final int t1))
              TimedToken(text: t, t0Ms: t0, t1Ms: t1),
        ],
      );
    }
    // coverage:ignore-start
    return TimedTranscript(text: (message ?? '') as String);
    // coverage:ignore-end
  }

  static List<Object> _encodeTokens(List<TimedToken> tokens) => [
    for (final tok in tokens) (tok.text, tok.t0Ms, tok.t1Ms),
  ];

  /// Runs one serialized offline transcription request on the worker isolate.
  Future<String> run(
    ffi.Pointer<ffi.Void> session,
    Float32List pcm, {
    List<String> vocabulary = const [],
    String? language,
  }) => _send((
    'run',
    session.address,
    TransferableTypedData.fromList([pcm]),
    List<String>.unmodifiable(vocabulary),
    language,
  ));

  /// Runs one serialized offline transcription request and returns token
  /// timestamps alongside text.
  Future<TimedTranscript> runTimed(
    ffi.Pointer<ffi.Void> session,
    Float32List pcm, {
    List<String> vocabulary = const [],
    String? language,
  }) async => _decodeTimed(
    await _sendRaw((
      'run_timed',
      session.address,
      TransferableTypedData.fromList([pcm]),
      List<String>.unmodifiable(vocabulary),
      language,
    )),
  );

  /// Feeds one PCM16-converted float32 chunk to an active native stream and
  /// returns the latest transcript snapshot.
  Future<String> streamFeed(
    ffi.Pointer<ffi.Void> session,
    Float32List pcm,
  ) => _send((
    'stream_feed',
    session.address,
    TransferableTypedData.fromList([pcm]),
  ));

  /// Feeds one PCM16-converted float32 chunk to an active native stream and
  /// returns the latest transcript snapshot with token timestamps.
  Future<TimedTranscript> streamFeedTimed(
    ffi.Pointer<ffi.Void> session,
    Float32List pcm,
  ) async => _decodeTimed(
    await _sendRaw((
      'stream_feed_timed',
      session.address,
      TransferableTypedData.fromList([pcm]),
    )),
  );

  /// Replaces the active native stream's vocabulary terms on the worker
  /// isolate.
  Future<void> streamSetVocabulary(
    ffi.Pointer<ffi.Void> session, {
    List<String> vocabulary = const [],
    String? language,
  }) async {
    await _send((
      'stream_set_vocab',
      session.address,
      List<String>.unmodifiable(vocabulary),
      language,
    ));
  }

  /// Finalizes an active native stream on the worker isolate and returns the
  /// final transcript snapshot.
  Future<String> streamFinalize(ffi.Pointer<ffi.Void> session) =>
      _send(('stream_finalize', session.address));

  /// Finalizes an active native stream on the worker isolate and returns the
  /// final transcript snapshot with token timestamps.
  Future<TimedTranscript> streamFinalizeTimed(
    ffi.Pointer<ffi.Void> session,
  ) async => _decodeTimed(
    await _sendRaw(('stream_finalize_timed', session.address)),
  );

  /// Runs contrastive GigaAM acoustic span rescoring on the worker isolate.
  Future<AcousticRescoreResult?> rescoreSpan(
    ffi.Pointer<ffi.Void> session, {
    required int t0Ms,
    required int t1Ms,
    required String leftContext,
    required String expectedSpan,
    required String rightContext,
    String? heardSpan,
    double ilmWeight = 0.2,
  }) async {
    final res = await _sendRaw((
      'rescore_span',
      session.address,
      t0Ms,
      t1Ms,
      leftContext,
      expectedSpan,
      heardSpan,
      rightContext,
      ilmWeight,
    ));
    if (res case (
      final double expectedScore,
      final double heardScore,
      final double deltaScore,
      final double expectedMinTokenLogp,
      final double heardMinTokenLogp,
      final int expectedTokenCount,
      final int heardTokenCount,
      final int frameCount,
    )) {
      return AcousticRescoreResult(
        expectedScore: expectedScore,
        heardScore: heardScore,
        deltaScore: deltaScore,
        expectedMinTokenLogp: expectedMinTokenLogp,
        heardMinTokenLogp: heardMinTokenLogp,
        expectedTokenCount: expectedTokenCount,
        heardTokenCount: heardTokenCount,
        frameCount: frameCount,
      );
    }
    return null;
  }

  /// Runs local GigaAM beam re-decoding on the worker isolate.
  Future<String?> redecodeSpan(
    ffi.Pointer<ffi.Void> session, {
    required int t0Ms,
    required int t1Ms,
    required String leftContext,
    required String expectedSpan,
    required String rightContext,
    int beamSize = 4,
  }) async {
    final res = await _sendRaw((
      'redecode_span',
      session.address,
      t0Ms,
      t1Ms,
      leftContext,
      expectedSpan,
      rightContext,
      beamSize,
    ));
    return res is String ? res : null;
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
      if (out == null) return;
      try {
        TranscribeBindings resolveBindings() => bindings ??= libraryPath == null
            ? TranscribeBindings()
            : TranscribeBindings.fromLibrary(
                ffi.DynamicLibrary.open(libraryPath),
              );
        switch (message) {
          case (
            'run',
            final int address,
            final TransferableTypedData transferred,
            final List<String> terms,
            final String? language,
          ):
            final lib = resolveBindings();
            final samples = transferred.materialize().asFloat32List();
            final ptr = ffi.Pointer<ffi.Void>.fromAddress(address);
            final status = lib.run(
              ptr,
              samples,
              vocabulary: terms,
              language: language,
            );
            if (status != TranscribeBindings.statusOk) {
              out.send((
                'error',
                'cannot transcribe audio: ${lib.statusString(status)}',
              ));
              return;
            }
            out.send(lib.fullText(ptr));
          case (
            'run_timed',
            final int address,
            final TransferableTypedData transferred,
            final List<String> terms,
            final String? language,
          ):
            final lib = resolveBindings();
            final samples = transferred.materialize().asFloat32List();
            final ptr = ffi.Pointer<ffi.Void>.fromAddress(address);
            final status = lib.run(
              ptr,
              samples,
              vocabulary: terms,
              language: language,
            );
            if (status != TranscribeBindings.statusOk) {
              out.send((
                'error',
                'cannot transcribe audio: ${lib.statusString(status)}',
              ));
              return;
            }
            out.send((lib.fullText(ptr), _encodeTokens(lib.tokens(ptr))));
          case (
            'stream_feed',
            final int address,
            final TransferableTypedData transferred,
          ):
            final lib = resolveBindings();
            final samples = transferred.materialize().asFloat32List();
            final ptr = ffi.Pointer<ffi.Void>.fromAddress(address);
            final status = lib.streamFeed(ptr, samples);
            if (status != TranscribeBindings.statusOk) {
              out.send((
                'error',
                'cannot feed stream: ${lib.statusString(status)}',
              ));
              return;
            }
            out.send(lib.streamText(ptr));
          case (
            'stream_feed_timed',
            final int address,
            final TransferableTypedData transferred,
          ):
            final lib = resolveBindings();
            final samples = transferred.materialize().asFloat32List();
            final ptr = ffi.Pointer<ffi.Void>.fromAddress(address);
            final status = lib.streamFeed(ptr, samples);
            if (status != TranscribeBindings.statusOk) {
              out.send((
                'error',
                'cannot feed stream: ${lib.statusString(status)}',
              ));
              return;
            }
            out.send((lib.streamText(ptr), _encodeTokens(lib.tokens(ptr))));
          case (
            'stream_set_vocab',
            final int address,
            final List<String> terms,
            final String? language,
          ):
            final lib = resolveBindings();
            final ptr = ffi.Pointer<ffi.Void>.fromAddress(address);
            lib.streamSetVocabulary(
              ptr,
              vocabulary: terms,
              language: language,
            );
            out.send('');
          case ('stream_finalize', final int address):
            final lib = resolveBindings();
            final ptr = ffi.Pointer<ffi.Void>.fromAddress(address);
            final status = lib.streamFinalize(ptr);
            if (status != TranscribeBindings.statusOk) {
              out.send((
                'error',
                'cannot finalize stream: ${lib.statusString(status)}',
              ));
              return;
            }
            out.send(lib.streamText(ptr));
          case ('stream_finalize_timed', final int address):
            final lib = resolveBindings();
            final ptr = ffi.Pointer<ffi.Void>.fromAddress(address);
            final status = lib.streamFinalize(ptr);
            if (status != TranscribeBindings.statusOk) {
              out.send((
                'error',
                'cannot finalize stream: ${lib.statusString(status)}',
              ));
              return;
            }
            out.send((lib.streamText(ptr), _encodeTokens(lib.tokens(ptr))));
          case (
            'rescore_span',
            final int address,
            final int t0Ms,
            final int t1Ms,
            final String leftContext,
            final String expectedSpan,
            final String? heardSpan,
            final String rightContext,
            final double ilmWeight,
          ):
            final lib = resolveBindings();
            final ptr = ffi.Pointer<ffi.Void>.fromAddress(address);
            final r = lib.gigaamRescoreSpan(
              ptr,
              t0Ms: t0Ms,
              t1Ms: t1Ms,
              leftContext: leftContext,
              expectedSpan: expectedSpan,
              heardSpan: heardSpan,
              rightContext: rightContext,
              ilmWeight: ilmWeight,
            );
            out.send(
              r == null
                  ? null
                  : (
                      r.expectedScore,
                      r.heardScore,
                      r.deltaScore,
                      r.expectedMinTokenLogp,
                      r.heardMinTokenLogp,
                      r.expectedTokenCount,
                      r.heardTokenCount,
                      r.frameCount,
                    ),
            );
          case (
            'redecode_span',
            final int address,
            final int t0Ms,
            final int t1Ms,
            final String leftContext,
            final String expectedSpan,
            final String rightContext,
            final int beamSize,
          ):
            final lib = resolveBindings();
            final ptr = ffi.Pointer<ffi.Void>.fromAddress(address);
            out.send(
              lib.gigaamRedecodeSpan(
                ptr,
                t0Ms: t0Ms,
                t1Ms: t1Ms,
                leftContext: leftContext,
                expectedSpan: expectedSpan,
                rightContext: rightContext,
                beamSize: beamSize,
              ),
            );
        }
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
  /// runs offline inference and native streaming calls on a persistent worker
  /// isolate via [OfflineTranscribeWorker]. [spawnWorker] overrides worker
  /// isolate creation for tests.
  /// [vadModelPath] optionally points to a `transcribe.cpp` VAD GGUF model
  /// (such as Silero VAD v6.2); when present and loadable, offline-only
  /// models use native neural VAD probabilities, falling back to adaptive
  /// energy detection otherwise. [vad] overrides the detector in tests.
  /// [vocabulary] optionally supplies reference-text terms for model-side
  /// phrase boosting during offline `transcribe_run` and native streaming
  /// calls.
  /// [nThreads] optionally overrides CPU thread count; production defaults
  /// to `Platform.numberOfProcessors.clamp(1, 4)` to avoid Android big.LITTLE
  /// barrier contention.
  TranscribeEngine(
    String modelPath, {
    String? vadModelPath,
    String? language,
    int? nThreads,
    List<String> vocabulary = const [],
    TranscribeBindings Function()? open,
    Future<String> Function(ffi.Pointer<ffi.Void> session, Float32List pcm)?
    runOffline,
    Future<OfflineTranscribeWorker> Function()? spawnWorker,
    VoiceActivityDetector? vad,
  }) : _open = open ?? TranscribeBindings.new,
       _runOfflineOverride = runOffline,
       _spawnWorker =
           spawnWorker ?? (open == null ? OfflineTranscribeWorker.spawn : null),
       _useIsolateOffline =
           runOffline == null && (spawnWorker != null || open == null),
       _useIsolateStreaming = spawnWorker != null || open == null,
       _language = (language == null || language.trim().isEmpty)
           ? null
           : language.trim(),
       _vocabulary = List<String>.unmodifiable(vocabulary) {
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
  final Future<OfflineTranscribeWorker> Function()? _spawnWorker;
  final bool _useIsolateOffline;
  final bool _useIsolateStreaming;
  final String? _language;
  List<String> _vocabulary;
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

  /// Optional push callback invoked when background offline decoding,
  /// streaming updates, or post-locate re-decoding updates the transcript
  /// snapshot.
  void Function(String text)? onText;

  /// Optional push callback invoked when a background job fails while the take
  /// is still active.
  void Function(Object error)? onError;

  final List<String> _committedSegments = [];
  final List<(int slotIndex, Float32List pcm)> _unboostedSegments = [];
  final List<Float32List> _pendingStreamChunks = [];
  var _unboostedSamples = 0;
  var _takeEpoch = 0;
  Future<void> _offlineQueue = Future<void>.value();
  var _inFlightJobs = 0;
  (Object, StackTrace)? _offlineError;
  var _streamText = '';
  List<TimedToken> _lastTokens = const [];
  var _streamFeedQueued = false;
  var _active = false;
  var _buffered = false;
  var _disposePending = false;
  var _disposed = false;

  /// Token-level timestamps corresponding to the most recent transcript.
  List<TimedToken> get lastTokens => _lastTokens;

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
  String get version => _bindings.version();

  /// Prepares asynchronous runtime assets before streaming begins.
  /// Pre-spawns the native worker isolate when running with a real library.
  Future<void> prepare({
    void Function(TranscribePrepareProgress progress)? onProgress,
  }) async {
    if (_spawnWorker != null && !_disposed) {
      await _ensureOfflineWorker();
    }
  }

  /// Begins a transcription run with library defaults.
  ///
  /// Streaming models start a native stream; offline-only models (where
  /// `transcribe_stream_begin` returns `TRANSCRIBE_ERR_NOT_IMPLEMENTED`)
  /// segment speech via [_vad] and transcribe utterances incrementally in the
  /// background, flushing any remaining speech on [finalize].
  void begin() {
    _requireLive();
    final status = _bindings.streamBegin(
      _session,
      vocabulary: _vocabulary,
      language: _language,
    );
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
    _pendingStreamChunks.clear();
    _streamFeedQueued = false;
    _streamText = '';
    _lastTokens = const [];
    _offlineError = null;
    _active = true;
  }

  /// Feeds 16 kHz mono float32 PCM. Empty input is a no-op.
  void feed(Float32List pcm) {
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
    if (_useIsolateStreaming) {
      final pendingError = _offlineError;
      if (pendingError != null) {
        _offlineError = null;
        Error.throwWithStackTrace(pendingError.$1, pendingError.$2);
      }
      _pendingStreamChunks.add(Float32List.fromList(pcm));
      if (!_streamFeedQueued) {
        _streamFeedQueued = true;
        final epoch = _takeEpoch;
        _enqueueJob(() async {
          final merged = _takePendingStreamPcm();
          if (_disposed || epoch != _takeEpoch || merged.isEmpty) return;
          final worker = await _ensureOfflineWorker();
          final timed = await worker.streamFeedTimed(_session, merged);
          if (_disposed || epoch != _takeEpoch) return;
          _lastTokens = timed.tokens;
          if (timed.text != _streamText) {
            _streamText = timed.text;
            if (_active && !_disposed) onText?.call(_streamText);
          }
        });
      }
      return;
    }
    final status = _bindings.streamFeed(_session, pcm);
    if (status != TranscribeBindings.statusOk) {
      throw TranscribeEngineException(
        'cannot feed stream: ${_describe(status)}',
      );
    }
    _lastTokens = _bindings.tokens(_session);
  }

  Float32List _takePendingStreamPcm() {
    _streamFeedQueued = false;
    if (_pendingStreamChunks.isEmpty) return Float32List(0);
    if (_pendingStreamChunks.length == 1) {
      return _pendingStreamChunks.removeAt(0);
    }
    var total = 0;
    for (final chunk in _pendingStreamChunks) {
      total += chunk.length;
    }
    final merged = Float32List(total);
    var offset = 0;
    for (final chunk in _pendingStreamChunks) {
      merged.setRange(offset, offset + chunk.length, chunk);
      offset += chunk.length;
    }
    _pendingStreamChunks.clear();
    return merged;
  }

  /// Current authoritative transcript snapshot.
  ///
  /// For offline-only models, returns all VAD-segmented utterances decoded so
  /// far during the take. For worker-backed native streams, returns the latest
  /// snapshot published by the worker isolate without touching native state.
  String text() {
    _requireLive();
    if (!_active) return '';
    if (_buffered) return _joinCommittedSegments();
    if (_useIsolateStreaming) return _streamText;
    return _bindings.streamText(_session);
  }

  /// Ends input, flushes remaining text, and returns the final transcript.
  ///
  /// Offline-only models flush any in-progress speech segment and await the
  /// serialized worker queue so stopping a recording does not stall rendering.
  Future<String> finalize() async {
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
    if (_useIsolateStreaming) {
      final epoch = _takeEpoch;
      var finalText = _streamText;
      _enqueueJob(() async {
        if (epoch != _takeEpoch || _offlineError != null) return;
        final worker = await _ensureOfflineWorker();
        final timed = await worker.streamFinalizeTimed(_session);
        finalText = timed.text;
        _lastTokens = timed.tokens;
      });
      await _offlineQueue;
      final error = _offlineError;
      _offlineError = null;
      _pendingStreamChunks.clear();
      _streamFeedQueued = false;
      _streamText = '';
      if (error != null) Error.throwWithStackTrace(error.$1, error.$2);
      return finalText;
    }
    final status = _bindings.streamFinalize(_session);
    if (status != TranscribeBindings.statusOk) {
      throw TranscribeEngineException(
        'cannot finalize stream: ${_describe(status)}',
      );
    }
    _lastTokens = _bindings.tokens(_session);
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

  static bool _stringListsEqual(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Updates reference-text vocabulary terms used for phrase boosting on
  /// active native streams and subsequent offline utterances.
  ///
  /// When non-empty vocabulary arrives for the first time mid-take during
  /// free recitation with an offline-only model, re-decodes the capped initial
  /// unboosted segments once in-place and immediately releases their retained
  /// PCM buffers.
  void setVocabulary(List<String> vocabulary) {
    if (_stringListsEqual(_vocabulary, vocabulary)) return;
    final wasEmpty = _vocabulary.isEmpty;
    _vocabulary = List<String>.unmodifiable(vocabulary);
    if (_active && !_buffered && !_disposed) {
      if (_useIsolateStreaming) {
        final epoch = _takeEpoch;
        final terms = _vocabulary;
        _enqueueJob(() async {
          if (_disposed ||
              !_active ||
              epoch != _takeEpoch ||
              !identical(terms, _vocabulary)) {
            return;
          }
          final worker = await _ensureOfflineWorker();
          await worker.streamSetVocabulary(
            _session,
            vocabulary: terms,
            language: _language,
          );
        });
        return;
      }
      _bindings.streamSetVocabulary(
        _session,
        vocabulary: _vocabulary,
        language: _language,
      );
      return;
    }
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

  Future<OfflineTranscribeWorker> _ensureOfflineWorker() async {
    final existing = _offlineWorker;
    if (existing != null) return existing;
    final spawn = _spawnWorker!;
    final pending = _offlineWorkerInit ??= spawn();
    final worker = await pending;
    if (_disposed) {
      worker.close();
      throw const TranscribeEngineException('engine is disposed');
    }
    _offlineWorker = worker;
    return worker;
  }

  Future<String> _runInOfflineWorker(Float32List segment) async {
    final worker = await _ensureOfflineWorker();
    final timed = await worker.runTimed(
      _session,
      segment,
      vocabulary: _vocabulary,
      language: _language,
    );
    _lastTokens = timed.tokens;
    return timed.text;
  }

  Future<String> _transcribeOfflineSegment(Float32List segment) async {
    final override = _runOfflineOverride;
    if (override != null) {
      return override(_session, segment);
    }
    if (_useIsolateOffline) {
      return _runInOfflineWorker(segment);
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
    _lastTokens = _bindings.tokens(_session);
    return _bindings.fullText(_session);
  }

  /// Runs contrastive GigaAM acoustic span rescoring over cached encoder
  /// frames in `[t0Ms, t1Ms]`. Returns `null` when disposed, invalid, or
  /// unsupported by the loaded model/library.
  Future<AcousticRescoreResult?> rescoreSpan({
    required int t0Ms,
    required int t1Ms,
    required String leftContext,
    required String expectedSpan,
    required String rightContext,
    String? heardSpan,
    double ilmWeight = 0.2,
  }) async {
    if (_disposed || expectedSpan.trim().isEmpty || t1Ms <= t0Ms) return null;
    if (_useIsolateStreaming || _useIsolateOffline) {
      final completer = Completer<AcousticRescoreResult?>();
      _enqueueJob(() async {
        if (_disposed) {
          completer.complete(null);
          return;
        }
        try {
          final worker = await _ensureOfflineWorker();
          final result = await worker.rescoreSpan(
            _session,
            t0Ms: t0Ms,
            t1Ms: t1Ms,
            leftContext: leftContext,
            expectedSpan: expectedSpan,
            heardSpan: heardSpan,
            rightContext: rightContext,
            ilmWeight: ilmWeight,
          );
          completer.complete(result);
        } on Object catch (_) {
          completer.complete(null);
        }
      });
      return completer.future;
    }
    if (!_bindings.supportsRescore) return null;
    return _bindings.gigaamRescoreSpan(
      _session,
      t0Ms: t0Ms,
      t1Ms: t1Ms,
      leftContext: leftContext,
      expectedSpan: expectedSpan,
      heardSpan: heardSpan,
      rightContext: rightContext,
      ilmWeight: ilmWeight,
    );
  }

  /// Runs local GigaAM beam re-decoding over cached encoder frames in
  /// `[t0Ms, t1Ms]`. Returns `null` when disposed, invalid, or unsupported.
  Future<String?> redecodeSpan({
    required int t0Ms,
    required int t1Ms,
    required String leftContext,
    required String expectedSpan,
    required String rightContext,
    int beamSize = 4,
  }) async {
    if (_disposed || expectedSpan.trim().isEmpty || t1Ms <= t0Ms) return null;
    if (_useIsolateStreaming || _useIsolateOffline) {
      final completer = Completer<String?>();
      _enqueueJob(() async {
        if (_disposed) {
          completer.complete(null);
          return;
        }
        try {
          final worker = await _ensureOfflineWorker();
          final result = await worker.redecodeSpan(
            _session,
            t0Ms: t0Ms,
            t1Ms: t1Ms,
            leftContext: leftContext,
            expectedSpan: expectedSpan,
            rightContext: rightContext,
            beamSize: beamSize,
          );
          completer.complete(result);
        } on Object catch (_) {
          completer.complete(null);
        }
      });
      return completer.future;
    }
    if (!_bindings.supportsRedecode) return null;
    return _bindings.gigaamRedecodeSpan(
      _session,
      t0Ms: t0Ms,
      t1Ms: t1Ms,
      leftContext: leftContext,
      expectedSpan: expectedSpan,
      rightContext: rightContext,
      beamSize: beamSize,
    );
  }

  /// Frees the session and its owned model. Idempotent.
  ///
  /// If an offline or streaming inference call is still running on a worker
  /// isolate, defers native teardown until that call completes.
  void dispose() {
    onText = null;
    onError = null;
    if (_disposed) return;
    _disposed = true;
    _active = false;
    _buffered = false;
    _vad.reset();
    _clearUnboostedBuffer();
    _pendingStreamChunks.clear();
    _streamFeedQueued = false;
    _streamText = '';
    _lastTokens = const [];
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
