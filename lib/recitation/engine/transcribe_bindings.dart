import 'dart:ffi' as ffi;
import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:mneme/recitation/engine/timed_transcript.dart';
import 'package:path/path.dart' as p;

export 'package:mneme/recitation/engine/timed_transcript.dart';

/// Raw Dart FFI bindings for the transcribe.cpp C API subset the app uses.
///
/// Covers file-backed streaming and offline transcription: open a session
/// on a model file, either stream 16 kHz mono float32 PCM (reading the
/// authoritative `full_text` snapshot) or run one-shot offline inference
/// via `transcribe_run` and `transcribe_full_text` for models without
/// native streaming. Everything else lives upstream in
/// `third_party/transcribe.cpp/include/transcribe.h`.
class TranscribeBindings {
  /// Loads `libtranscribe.so` from the candidate locations.
  TranscribeBindings() : this.fromLibrary(_openLibrary());

  /// Binds entry points from an already-opened library (tests).
  TranscribeBindings.fromLibrary(this._lib) {
    _version = _lib
        .lookupFunction<
          ffi.Pointer<Utf8> Function(),
          ffi.Pointer<Utf8> Function()
        >('transcribe_version');
    _statusString = _lib
        .lookupFunction<
          ffi.Pointer<Utf8> Function(ffi.Int32),
          ffi.Pointer<Utf8> Function(int)
        >('transcribe_status_string');
    _open = _lib
        .lookupFunction<
          ffi.Int32 Function(
            ffi.Pointer<Utf8>,
            ffi.Pointer<ffi.Void>,
            ffi.Pointer<ffi.Void>,
            ffi.Pointer<ffi.Pointer<ffi.Void>>,
          ),
          int Function(
            ffi.Pointer<Utf8>,
            ffi.Pointer<ffi.Void>,
            ffi.Pointer<ffi.Void>,
            ffi.Pointer<ffi.Pointer<ffi.Void>>,
          )
        >('transcribe_open');
    _sessionParamsInit = _lib
        .lookupFunction<
          ffi.Void Function(ffi.Pointer<_SessionParams>),
          void Function(ffi.Pointer<_SessionParams>)
        >('transcribe_session_params_init');
    _sessionFree = _lib
        .lookupFunction<
          ffi.Void Function(ffi.Pointer<ffi.Void>),
          void Function(ffi.Pointer<ffi.Void>)
        >('transcribe_session_free');
    _runParamsInit = _lib
        .lookupFunction<
          ffi.Void Function(ffi.Pointer<_RunParams>),
          void Function(ffi.Pointer<_RunParams>)
        >('transcribe_run_params_init');
    _run = _lib
        .lookupFunction<
          ffi.Int32 Function(
            ffi.Pointer<ffi.Void>,
            ffi.Pointer<ffi.Float>,
            ffi.Int32,
            ffi.Pointer<ffi.Void>,
          ),
          int Function(
            ffi.Pointer<ffi.Void>,
            ffi.Pointer<ffi.Float>,
            int,
            ffi.Pointer<ffi.Void>,
          )
        >('transcribe_run');
    _fullText = _lib
        .lookupFunction<
          ffi.Pointer<Utf8> Function(ffi.Pointer<ffi.Void>),
          ffi.Pointer<Utf8> Function(ffi.Pointer<ffi.Void>)
        >('transcribe_full_text');
    _streamBegin = _lib
        .lookupFunction<
          ffi.Int32 Function(
            ffi.Pointer<ffi.Void>,
            ffi.Pointer<ffi.Void>,
            ffi.Pointer<ffi.Void>,
          ),
          int Function(
            ffi.Pointer<ffi.Void>,
            ffi.Pointer<ffi.Void>,
            ffi.Pointer<ffi.Void>,
          )
        >('transcribe_stream_begin');
    _streamFeed = _lib
        .lookupFunction<
          ffi.Int32 Function(
            ffi.Pointer<ffi.Void>,
            ffi.Pointer<ffi.Float>,
            ffi.Int32,
            ffi.Pointer<ffi.Void>,
          ),
          int Function(
            ffi.Pointer<ffi.Void>,
            ffi.Pointer<ffi.Float>,
            int,
            ffi.Pointer<ffi.Void>,
          )
        >('transcribe_stream_feed');
    _streamFinalize = _lib
        .lookupFunction<
          ffi.Int32 Function(ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Void>),
          int Function(ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Void>)
        >('transcribe_stream_finalize');
    _streamReset = _lib
        .lookupFunction<
          ffi.Void Function(ffi.Pointer<ffi.Void>),
          void Function(ffi.Pointer<ffi.Void>)
        >('transcribe_stream_reset');
    _streamRevision = _lib
        .lookupFunction<
          ffi.Int32 Function(ffi.Pointer<ffi.Void>),
          int Function(ffi.Pointer<ffi.Void>)
        >('transcribe_stream_revision');
    _streamTextInit = _lib
        .lookupFunction<
          ffi.Void Function(ffi.Pointer<_StreamText>),
          void Function(ffi.Pointer<_StreamText>)
        >('transcribe_stream_text_init');
    _streamGetText = _lib
        .lookupFunction<
          ffi.Int32 Function(ffi.Pointer<ffi.Void>, ffi.Pointer<_StreamText>),
          int Function(ffi.Pointer<ffi.Void>, ffi.Pointer<_StreamText>)
        >('transcribe_stream_get_text');
    _streamSetVocabulary = _lib
        .lookupFunction<
          ffi.Int32 Function(ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Void>),
          int Function(ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Void>)
        >('transcribe_stream_set_vocabulary');
    _modelLoadFile = _lib
        .lookupFunction<
          ffi.Int32 Function(
            ffi.Pointer<Utf8>,
            ffi.Pointer<ffi.Void>,
            ffi.Pointer<ffi.Pointer<ffi.Void>>,
          ),
          int Function(
            ffi.Pointer<Utf8>,
            ffi.Pointer<ffi.Void>,
            ffi.Pointer<ffi.Pointer<ffi.Void>>,
          )
        >('transcribe_model_load_file');
    _modelFree = _lib
        .lookupFunction<
          ffi.Void Function(ffi.Pointer<ffi.Void>),
          void Function(ffi.Pointer<ffi.Void>)
        >('transcribe_model_free');
    _vadSessionInit = _lib
        .lookupFunction<
          ffi.Int32 Function(
            ffi.Pointer<ffi.Void>,
            ffi.Pointer<ffi.Void>,
            ffi.Pointer<ffi.Pointer<ffi.Void>>,
          ),
          int Function(
            ffi.Pointer<ffi.Void>,
            ffi.Pointer<ffi.Void>,
            ffi.Pointer<ffi.Pointer<ffi.Void>>,
          )
        >('transcribe_vad_session_init');
    _vadSessionFree = _lib
        .lookupFunction<
          ffi.Void Function(ffi.Pointer<ffi.Void>),
          void Function(ffi.Pointer<ffi.Void>)
        >('transcribe_vad_session_free');
    _vadStreamFeed = _lib
        .lookupFunction<
          ffi.Int32 Function(
            ffi.Pointer<ffi.Void>,
            ffi.Pointer<ffi.Float>,
            ffi.Int32,
          ),
          int Function(ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Float>, int)
        >('transcribe_vad_stream_feed');
    _vadStreamFlush = _lib
        .lookupFunction<
          ffi.Int32 Function(ffi.Pointer<ffi.Void>),
          int Function(ffi.Pointer<ffi.Void>)
        >('transcribe_vad_stream_flush');
    _vadStreamReset = _lib
        .lookupFunction<
          ffi.Void Function(ffi.Pointer<ffi.Void>),
          void Function(ffi.Pointer<ffi.Void>)
        >('transcribe_vad_stream_reset');
    _vadResultInit = _lib
        .lookupFunction<
          ffi.Void Function(ffi.Pointer<_VadResult>),
          void Function(ffi.Pointer<_VadResult>)
        >('transcribe_vad_result_init');
    _vadGetResult = _lib
        .lookupFunction<
          ffi.Int32 Function(ffi.Pointer<ffi.Void>, ffi.Pointer<_VadResult>),
          int Function(ffi.Pointer<ffi.Void>, ffi.Pointer<_VadResult>)
        >('transcribe_vad_get_result');
    _vadProbs = _lib
        .lookupFunction<
          ffi.Pointer<ffi.Float> Function(ffi.Pointer<ffi.Void>),
          ffi.Pointer<ffi.Float> Function(ffi.Pointer<ffi.Void>)
        >('transcribe_vad_probs');
    _nTokens = _lib
        .lookupFunction<
          ffi.Int32 Function(ffi.Pointer<ffi.Void>),
          int Function(ffi.Pointer<ffi.Void>)
        >('transcribe_n_tokens');
    _tokenInit = _lib
        .lookupFunction<
          ffi.Void Function(ffi.Pointer<_TranscribeToken>),
          void Function(ffi.Pointer<_TranscribeToken>)
        >('transcribe_token_init');
    _getToken = _lib
        .lookupFunction<
          ffi.Int32 Function(
            ffi.Pointer<ffi.Void>,
            ffi.Int32,
            ffi.Pointer<_TranscribeToken>,
          ),
          int Function(
            ffi.Pointer<ffi.Void>,
            int,
            ffi.Pointer<_TranscribeToken>,
          )
        >('transcribe_get_token');
    try {
      _rescoreResultInit = _lib
          .lookupFunction<
            ffi.Void Function(ffi.Pointer<_GigaamRescoreResult>),
            void Function(ffi.Pointer<_GigaamRescoreResult>)
          >('transcribe_gigaam_rescore_result_init');
      _rescoreSpan = _lib
          .lookupFunction<
            ffi.Int32 Function(
              ffi.Pointer<ffi.Void>,
              ffi.Int64,
              ffi.Int64,
              ffi.Pointer<Utf8>,
              ffi.Pointer<Utf8>,
              ffi.Pointer<Utf8>,
              ffi.Pointer<Utf8>,
              ffi.Float,
              ffi.Pointer<_GigaamRescoreResult>,
            ),
            int Function(
              ffi.Pointer<ffi.Void>,
              int,
              int,
              ffi.Pointer<Utf8>,
              ffi.Pointer<Utf8>,
              ffi.Pointer<Utf8>,
              ffi.Pointer<Utf8>,
              double,
              ffi.Pointer<_GigaamRescoreResult>,
            )
          >('transcribe_gigaam_rescore_span');
      // Older native libraries may not export the rescore symbols yet.
      // ignore: avoid_catching_errors
    } on ArgumentError {
      _rescoreResultInit = null;
      _rescoreSpan = null;
    }
    try {
      _redecodeSpan = _lib
          .lookupFunction<
            ffi.Int32 Function(
              ffi.Pointer<ffi.Void>,
              ffi.Int64,
              ffi.Int64,
              ffi.Pointer<Utf8>,
              ffi.Pointer<Utf8>,
              ffi.Pointer<Utf8>,
              ffi.Int32,
              ffi.Pointer<Utf8>,
              ffi.Size,
              ffi.Pointer<ffi.Int32>,
            ),
            int Function(
              ffi.Pointer<ffi.Void>,
              int,
              int,
              ffi.Pointer<Utf8>,
              ffi.Pointer<Utf8>,
              ffi.Pointer<Utf8>,
              int,
              ffi.Pointer<Utf8>,
              int,
              ffi.Pointer<ffi.Int32>,
            )
          >('transcribe_gigaam_redecode_span');
      // Older native libraries may not export the redecode symbol yet.
      // ignore: avoid_catching_errors
    } on ArgumentError {
      _redecodeSpan = null;
    }
  }

  /// Status code for success; every other code is a failure.
  static const int statusOk = 0;

  /// Status code when the loaded model does not implement an entry point
  /// (such as `transcribe_stream_begin` for offline-only models).
  static const int statusNotImplemented = 2;

  final ffi.DynamicLibrary _lib;
  late final ffi.Pointer<Utf8> Function() _version;
  late final ffi.Pointer<Utf8> Function(int) _statusString;
  late final int Function(
    ffi.Pointer<Utf8>,
    ffi.Pointer<ffi.Void>,
    ffi.Pointer<ffi.Void>,
    ffi.Pointer<ffi.Pointer<ffi.Void>>,
  )
  _open;
  late final void Function(ffi.Pointer<_SessionParams>) _sessionParamsInit;
  late final void Function(ffi.Pointer<ffi.Void>) _sessionFree;
  late final void Function(ffi.Pointer<_RunParams>) _runParamsInit;
  late final int Function(
    ffi.Pointer<ffi.Void>,
    ffi.Pointer<ffi.Float>,
    int,
    ffi.Pointer<ffi.Void>,
  )
  _run;
  late final ffi.Pointer<Utf8> Function(ffi.Pointer<ffi.Void>) _fullText;
  late final int Function(
    ffi.Pointer<ffi.Void>,
    ffi.Pointer<ffi.Void>,
    ffi.Pointer<ffi.Void>,
  )
  _streamBegin;
  late final int Function(
    ffi.Pointer<ffi.Void>,
    ffi.Pointer<ffi.Float>,
    int,
    ffi.Pointer<ffi.Void>,
  )
  _streamFeed;
  late final int Function(ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Void>)
  _streamFinalize;
  late final void Function(ffi.Pointer<ffi.Void>) _streamReset;
  late final int Function(ffi.Pointer<ffi.Void>) _streamRevision;
  late final void Function(ffi.Pointer<_StreamText>) _streamTextInit;
  late final int Function(ffi.Pointer<ffi.Void>, ffi.Pointer<_StreamText>)
  _streamGetText;
  late final int Function(ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Void>)
  _streamSetVocabulary;
  late final int Function(
    ffi.Pointer<Utf8>,
    ffi.Pointer<ffi.Void>,
    ffi.Pointer<ffi.Pointer<ffi.Void>>,
  )
  _modelLoadFile;
  late final void Function(ffi.Pointer<ffi.Void>) _modelFree;
  late final int Function(
    ffi.Pointer<ffi.Void>,
    ffi.Pointer<ffi.Void>,
    ffi.Pointer<ffi.Pointer<ffi.Void>>,
  )
  _vadSessionInit;
  late final void Function(ffi.Pointer<ffi.Void>) _vadSessionFree;
  late final int Function(ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Float>, int)
  _vadStreamFeed;
  late final int Function(ffi.Pointer<ffi.Void>) _vadStreamFlush;
  late final void Function(ffi.Pointer<ffi.Void>) _vadStreamReset;
  late final void Function(ffi.Pointer<_VadResult>) _vadResultInit;
  late final int Function(ffi.Pointer<ffi.Void>, ffi.Pointer<_VadResult>)
  _vadGetResult;
  late final ffi.Pointer<ffi.Float> Function(ffi.Pointer<ffi.Void>) _vadProbs;
  late final int Function(ffi.Pointer<ffi.Void>) _nTokens;
  late final void Function(ffi.Pointer<_TranscribeToken>) _tokenInit;
  late final int Function(
    ffi.Pointer<ffi.Void>,
    int,
    ffi.Pointer<_TranscribeToken>,
  )
  _getToken;
  late final void Function(ffi.Pointer<_GigaamRescoreResult>)?
  _rescoreResultInit;
  late final int Function(
    ffi.Pointer<ffi.Void>,
    int,
    int,
    ffi.Pointer<Utf8>,
    ffi.Pointer<Utf8>,
    ffi.Pointer<Utf8>,
    ffi.Pointer<Utf8>,
    double,
    ffi.Pointer<_GigaamRescoreResult>,
  )?
  _rescoreSpan;
  late final int Function(
    ffi.Pointer<ffi.Void>,
    int,
    int,
    ffi.Pointer<Utf8>,
    ffi.Pointer<Utf8>,
    ffi.Pointer<Utf8>,
    int,
    ffi.Pointer<Utf8>,
    int,
    ffi.Pointer<ffi.Int32>,
  )?
  _redecodeSpan;

  /// Opens the platform library; throws [ArgumentError] when absent from
  /// every candidate location.
  static ffi.DynamicLibrary _openLibrary() {
    // libraryCandidates is never empty; the initial error only survives
    // if it were.
    var last = ArgumentError('no library candidates');
    for (final candidate in libraryCandidates()) {
      try {
        return ffi.DynamicLibrary.open(candidate);
        // A missing candidate reports as ArgumentError; try the next one
        // instead of failing on the first miss.
        // ignore: avoid_catching_errors
      } on ArgumentError catch (e) {
        last = e;
      }
    }
    throw last;
  }

  /// Library locations in probe order: the platform path first, then the
  /// Flutter Linux bundle `lib` directory beside the executable.
  static List<String> libraryCandidates() {
    const base = 'libtranscribe.so';
    // Only Linux resolves a bundle directory; other platforms probe the
    // bare name. Unit tests run on Linux, so this branch is excluded.
    // coverage:ignore-start
    if (!Platform.isLinux) return [base];
    // coverage:ignore-end
    final bundleLib = p.join(p.dirname(Platform.resolvedExecutable), 'lib');
    return [base, p.join(bundleLib, base)];
  }

  /// Library version string, borrowed storage (do not free).
  String version() => _version().toDartString();

  /// Status description, borrowed storage (do not free).
  String statusString(int status) => _statusString(status).toDartString();

  /// Opens a session owning its model file. When [nThreads] is positive,
  /// populates `transcribe_session_params` so callers can cap CPU thread
  /// count (e.g. 4 on Android big.LITTLE CPUs).
  /// Returns the status and the session slot (null session on failure).
  (int, ffi.Pointer<ffi.Void>) openSession(
    String modelPath, {
    int? nThreads,
  }) {
    final path = modelPath.toNativeUtf8();
    final outSession = calloc<ffi.Pointer<ffi.Void>>();
    ffi.Pointer<_SessionParams>? sessionParams;
    try {
      if (nThreads != null && nThreads > 0) {
        sessionParams = calloc<_SessionParams>();
        _sessionParamsInit(sessionParams);
        sessionParams.ref.nThreads = nThreads;
      }
      final status = _open(
        path,
        ffi.nullptr,
        sessionParams == null ? ffi.nullptr : sessionParams.cast(),
        outSession,
      );
      return (status, outSession.value);
    } finally {
      if (sessionParams != null) calloc.free(sessionParams);
      calloc
        ..free(path)
        ..free(outSession);
    }
  }

  /// Frees a session (and its owned model). Null is a no-op upstream.
  void freeSession(ffi.Pointer<ffi.Void> session) => _sessionFree(session);

  /// Runs [body] with a heap-allocated `transcribe_run_params` populated from
  /// [vocabulary] and [language], or `ffi.nullptr` when both are empty.
  T _withRunParams<T>(
    List<String> vocabulary,
    String? language,
    T Function(ffi.Pointer<ffi.Void> params) body,
  ) {
    final hasLanguage = language != null && language.isNotEmpty;
    if (vocabulary.isEmpty && !hasLanguage) {
      return body(ffi.nullptr);
    }
    final params = calloc<_RunParams>();
    ffi.Pointer<Utf8>? nativeLanguage;
    ffi.Pointer<ffi.Pointer<Utf8>>? vocabPointers;
    final nativeTerms = <ffi.Pointer<Utf8>>[];
    try {
      _runParamsInit(params);
      if (hasLanguage) {
        nativeLanguage = language.toNativeUtf8();
        params.ref.language = nativeLanguage;
      }
      if (vocabulary.isNotEmpty) {
        vocabPointers = calloc<ffi.Pointer<Utf8>>(vocabulary.length);
        for (var i = 0; i < vocabulary.length; i++) {
          final nativeTerm = vocabulary[i].toNativeUtf8();
          nativeTerms.add(nativeTerm);
          vocabPointers[i] = nativeTerm;
        }
        params.ref
          ..vocabulary = vocabPointers
          ..nVocabulary = vocabulary.length;
      }
      return body(params.cast());
    } finally {
      nativeTerms.forEach(calloc.free);
      if (vocabPointers != null) calloc.free(vocabPointers);
      if (nativeLanguage != null) calloc.free(nativeLanguage);
      calloc.free(params);
    }
  }

  /// Runs offline transcription on 16 kHz mono float32 PCM.
  ///
  /// When [vocabulary] or [language] is non-empty, populates
  /// `transcribe_run_params` (ignored safely by models that do not support
  /// those features).
  int run(
    ffi.Pointer<ffi.Void> session,
    Float32List pcm, {
    List<String> vocabulary = const [],
    String? language,
  }) {
    final ptr = calloc<ffi.Float>(pcm.length);
    try {
      ptr.asTypedList(pcm.length).setAll(0, pcm);
      return _withRunParams(
        vocabulary,
        language,
        (params) => _run(session, ptr, pcm.length, params),
      );
    } finally {
      calloc.free(ptr);
    }
  }

  /// Clean transcript from the most recent offline run; empty when absent.
  String fullText(ffi.Pointer<ffi.Void> session) {
    final ptr = _fullText(session);
    return ptr == ffi.nullptr ? '' : ptr.toDartString();
  }

  /// Begins a streaming run with library defaults.
  ///
  /// When [vocabulary] or [language] is non-empty, populates
  /// `transcribe_run_params` (ignored safely by models that do not support
  /// those features).
  int streamBegin(
    ffi.Pointer<ffi.Void> session, {
    List<String> vocabulary = const [],
    String? language,
  }) => _withRunParams(
    vocabulary,
    language,
    (params) => _streamBegin(session, params, ffi.nullptr),
  );

  /// Feeds 16 kHz mono float32 PCM into the active stream.
  int streamFeed(ffi.Pointer<ffi.Void> session, Float32List pcm) {
    final ptr = calloc<ffi.Float>(pcm.length);
    try {
      ptr.asTypedList(pcm.length).setAll(0, pcm);
      return _streamFeed(session, ptr, pcm.length, ffi.nullptr);
    } finally {
      calloc.free(ptr);
    }
  }

  /// Ends input and flushes remaining text.
  int streamFinalize(ffi.Pointer<ffi.Void> session) =>
      _streamFinalize(session, ffi.nullptr);

  /// Abandons the stream and returns the session to idle.
  void streamReset(ffi.Pointer<ffi.Void> session) => _streamReset(session);

  /// Replaces the active stream's hotword/vocabulary biasing terms without
  /// resetting encoder or decoder state.
  int streamSetVocabulary(
    ffi.Pointer<ffi.Void> session, {
    List<String> vocabulary = const [],
    String? language,
  }) => _withRunParams(
    vocabulary,
    language,
    (params) => _streamSetVocabulary(session, params),
  );

  /// Monotonic snapshot revision; re-read text when it advances.
  int streamRevision(ffi.Pointer<ffi.Void> session) => _streamRevision(session);

  /// Authoritative `full_text` snapshot; throws [StateError] when the
  /// native accessor returns a non-OK status.
  String streamText(ffi.Pointer<ffi.Void> session) {
    final text = calloc<_StreamText>();
    try {
      _streamTextInit(text);
      final status = _streamGetText(session, text);
      if (status != statusOk) {
        throw StateError(
          'transcribe_stream_get_text failed: ${statusString(status)}',
        );
      }
      final ptr = text.ref.fullText;
      if (ptr == ffi.nullptr) return '';
      return ptr.toDartString();
    } finally {
      calloc.free(text);
    }
  }

  /// Opens a streaming VAD model and session (e.g. Silero VAD v6.2).
  ///
  /// On failure returns `(status, nullptr, nullptr)` without leaking the
  /// loaded model. Always pair a successful open with [freeVadSession].
  (int, ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Void>) openVadSession(
    String modelPath,
  ) {
    final path = modelPath.toNativeUtf8();
    final outModel = calloc<ffi.Pointer<ffi.Void>>();
    final outSession = calloc<ffi.Pointer<ffi.Void>>();
    try {
      final loadStatus = _modelLoadFile(path, ffi.nullptr, outModel);
      final model = outModel.value;
      if (loadStatus != statusOk || model == ffi.nullptr) {
        return (loadStatus, ffi.nullptr, ffi.nullptr);
      }
      final initStatus = _vadSessionInit(model, ffi.nullptr, outSession);
      final session = outSession.value;
      if (initStatus != statusOk || session == ffi.nullptr) {
        _modelFree(model);
        return (initStatus, ffi.nullptr, ffi.nullptr);
      }
      return (statusOk, model, session);
    } finally {
      calloc
        ..free(path)
        ..free(outModel)
        ..free(outSession);
    }
  }

  /// Frees a VAD session and its underlying model in safe teardown order.
  void freeVadSession(
    ffi.Pointer<ffi.Void> model,
    ffi.Pointer<ffi.Void> session,
  ) {
    _vadSessionFree(session);
    _modelFree(model);
  }

  /// Feeds 16 kHz mono float32 PCM into a streaming VAD session and returns
  /// `(status, frameProbabilities)` for frames judged during this call.
  (int, Float32List) vadStreamFeed(
    ffi.Pointer<ffi.Void> session,
    Float32List pcm,
  ) {
    final ptr = calloc<ffi.Float>(pcm.length);
    try {
      ptr.asTypedList(pcm.length).setAll(0, pcm);
      final status = _vadStreamFeed(session, ptr, pcm.length);
      if (status != statusOk) return (status, Float32List(0));
      return _readVadProbs(session);
    } finally {
      calloc.free(ptr);
    }
  }

  /// Flushes leftover audio in a streaming VAD session and returns any final
  /// frame probabilities.
  (int, Float32List) vadStreamFlush(ffi.Pointer<ffi.Void> session) {
    final status = _vadStreamFlush(session);
    if (status != statusOk) return (status, Float32List(0));
    return _readVadProbs(session);
  }

  /// Resets the streaming VAD state for a fresh take.
  void vadStreamReset(ffi.Pointer<ffi.Void> session) =>
      _vadStreamReset(session);

  (int, Float32List) _readVadProbs(ffi.Pointer<ffi.Void> session) {
    final result = calloc<_VadResult>();
    try {
      _vadResultInit(result);
      final status = _vadGetResult(session, result);
      if (status != statusOk) return (status, Float32List(0));
      final count = result.ref.nProbs;
      if (count <= 0) return (statusOk, Float32List(0));
      final probsPtr = _vadProbs(session);
      if (probsPtr == ffi.nullptr) return (statusOk, Float32List(0));
      return (statusOk, Float32List.fromList(probsPtr.asTypedList(count)));
    } finally {
      calloc.free(result);
    }
  }

  /// Reads per-token timestamps from the most recent offline or streaming run.
  List<TimedToken> tokens(ffi.Pointer<ffi.Void> session) {
    final count = _nTokens(session);
    if (count <= 0) return const [];
    final row = calloc<_TranscribeToken>();
    try {
      final out = <TimedToken>[];
      for (var i = 0; i < count; i++) {
        _tokenInit(row);
        if (_getToken(session, i, row) != statusOk) break;
        final textPtr = row.ref.text;
        if (textPtr == ffi.nullptr) continue;
        out.add(
          TimedToken(
            text: textPtr.toDartString(),
            t0Ms: row.ref.t0Ms,
            t1Ms: row.ref.t1Ms,
          ),
        );
      }
      return out;
    } finally {
      calloc.free(row);
    }
  }

  /// Whether the loaded native library exports GigaAM acoustic rescoring.
  bool get supportsRescore =>
      _rescoreResultInit != null && _rescoreSpan != null;

  /// Scores `(leftContext + expectedSpan + rightContext)` vs
  /// `(leftContext + heardSpan + rightContext)` over cached encoder frames in
  /// `[t0Ms, t1Ms]`. Returns `null` when unsupported or rescoring fails.
  AcousticRescoreResult? gigaamRescoreSpan(
    ffi.Pointer<ffi.Void> session, {
    required int t0Ms,
    required int t1Ms,
    required String leftContext,
    required String expectedSpan,
    required String rightContext,
    String? heardSpan,
    double ilmWeight = 0.2,
  }) {
    final init = _rescoreResultInit;
    final fn = _rescoreSpan;
    if (init == null || fn == null || expectedSpan.isEmpty) return null;
    final leftPtr = leftContext.toNativeUtf8();
    final expPtr = expectedSpan.toNativeUtf8();
    final heardPtr = heardSpan == null || heardSpan.isEmpty
        ? ffi.nullptr
        : heardSpan.toNativeUtf8();
    final rightPtr = rightContext.toNativeUtf8();
    final out = calloc<_GigaamRescoreResult>();
    try {
      init(out);
      final status = fn(
        session,
        t0Ms,
        t1Ms,
        leftPtr,
        expPtr,
        heardPtr,
        rightPtr,
        ilmWeight,
        out,
      );
      if (status != statusOk) return null;
      return AcousticRescoreResult(
        expectedScore: out.ref.expectedScore,
        heardScore: out.ref.heardScore,
        deltaScore: out.ref.deltaScore,
        expectedMinTokenLogp: out.ref.expectedMinTokenLogp,
        heardMinTokenLogp: out.ref.heardMinTokenLogp,
        expectedTokenCount: out.ref.nExpectedTokens,
        heardTokenCount: out.ref.nHeardTokens,
        frameCount: out.ref.nFrames,
      );
    } finally {
      calloc
        ..free(leftPtr)
        ..free(expPtr)
        ..free(rightPtr)
        ..free(out);
      if (heardPtr != ffi.nullptr) calloc.free(heardPtr);
    }
  }

  /// Whether the loaded native library exports GigaAM local span re-decoding.
  bool get supportsRedecode => _redecodeSpan != null;

  /// Re-decodes cached GigaAM encoder frames in `[t0Ms, t1Ms]` biased on the
  /// individual words of `leftContext`, `expectedSpan`, and `rightContext`.
  /// Returns the trimmed UTF-8 transcript, or `null` when unsupported/failed.
  String? gigaamRedecodeSpan(
    ffi.Pointer<ffi.Void> session, {
    required int t0Ms,
    required int t1Ms,
    required String leftContext,
    required String expectedSpan,
    required String rightContext,
    int beamSize = 4,
    int bufferBytes = 1024,
  }) {
    final fn = _redecodeSpan;
    if (fn == null || expectedSpan.isEmpty || bufferBytes <= 0) return null;
    final leftPtr = leftContext.toNativeUtf8();
    final expPtr = expectedSpan.toNativeUtf8();
    final rightPtr = rightContext.toNativeUtf8();
    final outBuf = calloc<ffi.Uint8>(bufferBytes).cast<Utf8>();
    final outFrames = calloc<ffi.Int32>();
    try {
      final status = fn(
        session,
        t0Ms,
        t1Ms,
        leftPtr,
        expPtr,
        rightPtr,
        beamSize,
        outBuf,
        bufferBytes,
        outFrames,
      );
      if (status != statusOk) return null;
      return outBuf.toDartString();
    } finally {
      calloc
        ..free(leftPtr)
        ..free(expPtr)
        ..free(rightPtr)
        ..free(outBuf)
        ..free(outFrames);
    }
  }
}

/// Full layout of `transcribe_stream_text` from `transcribe.h`.
///
/// Upstream checks `struct_size` against the full struct through
/// `raw_tentative_start_bytes`, so a shorter prefix fails with
/// `TRANSCRIBE_ERR_BAD_STRUCT_SIZE`. Always initialize via
/// `transcribe_stream_text_init` before calling `transcribe_stream_get_text`.
final class _StreamText extends ffi.Struct {
  @ffi.Uint64()
  external int structSize;

  external ffi.Pointer<Utf8> fullText;

  @ffi.Uint64()
  external int fullTextBytes;

  external ffi.Pointer<Utf8> committedText;

  @ffi.Uint64()
  external int committedTextBytes;

  external ffi.Pointer<Utf8> tentativeText;

  @ffi.Uint64()
  external int tentativeTextBytes;

  @ffi.Uint64()
  external int rawTentativeStartBytes;
}

/// Full layout of `transcribe_vad_result` from `include/transcribe/vad.h`.
final class _VadResult extends ffi.Struct {
  @ffi.Uint64()
  external int structSize;

  @ffi.Int32()
  external int nProbs;

  @ffi.Int64()
  external int firstFrame;

  @ffi.Int32()
  external int nSegments;
}

/// Full layout of `transcribe_run_params` from `include/transcribe.h`.
///
/// Always initialize via `transcribe_run_params_init` before overriding
/// individual fields so `struct_size` and enum defaults match upstream.
final class _RunParams extends ffi.Struct {
  @ffi.Uint64()
  external int structSize;

  @ffi.Int32()
  external int task;

  @ffi.Int32()
  external int timestamps;

  @ffi.Int32()
  external int pnc;

  @ffi.Int32()
  external int itn;

  @ffi.Int32()
  external int diarize;

  external ffi.Pointer<Utf8> language;

  external ffi.Pointer<Utf8> targetLanguage;

  @ffi.Bool()
  external bool keepSpecialTags;

  external ffi.Pointer<ffi.Void> family;

  @ffi.Int32()
  external int specKDrafts;

  external ffi.Pointer<ffi.Pointer<Utf8>> vocabulary;

  @ffi.Int32()
  external int nVocabulary;

  external ffi.Pointer<Utf8> prompt;

  external ffi.Pointer<Utf8> prefix;

  @ffi.Int32()
  external int transcriptStyle;
}

/// Full layout of `transcribe_session_params` from `include/transcribe.h`.
///
/// Always initialize via `transcribe_session_params_init` before overriding
/// fields so `struct_size` and defaults match upstream.
final class _SessionParams extends ffi.Struct {
  @ffi.Uint64()
  external int structSize;

  @ffi.Int32()
  external int nThreads;

  @ffi.Int32()
  external int kvType;

  @ffi.Int32()
  external int nCtx;
}

/// Full layout of `transcribe_token` from `include/transcribe.h`.
final class _TranscribeToken extends ffi.Struct {
  @ffi.Uint64()
  external int structSize;

  @ffi.Int32()
  external int id;

  @ffi.Float()
  external double p;

  @ffi.Int64()
  external int t0Ms;

  @ffi.Int64()
  external int t1Ms;

  @ffi.Int32()
  external int segIndex;

  @ffi.Int32()
  external int wordIndex;

  external ffi.Pointer<Utf8> text;
}

/// Full layout of `transcribe_gigaam_rescore_result` from
/// `include/transcribe.h`.
final class _GigaamRescoreResult extends ffi.Struct {
  @ffi.Uint64()
  external int structSize;

  @ffi.Float()
  external double expectedScore;

  @ffi.Float()
  external double heardScore;

  @ffi.Float()
  external double deltaScore;

  @ffi.Float()
  external double expectedMinTokenLogp;

  @ffi.Float()
  external double heardMinTokenLogp;

  @ffi.Int32()
  external int nExpectedTokens;

  @ffi.Int32()
  external int nHeardTokens;

  @ffi.Int32()
  external int nFrames;
}
