import 'dart:ffi' as ffi;
import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:mneme/recitation/engine/transcribe_exceptions.dart';
import 'package:path/path.dart' as p;

/// Raw Dart FFI bindings for the `tinyasr` C API (`include/tinyasr.h`).
class TinyAsrBindings {
  /// Loads `libtinyasr.so` from the candidate locations.
  TinyAsrBindings() : this.fromLibrary(_openLibrary());

  /// Binds entry points from an already-opened library (tests).
  TinyAsrBindings.fromLibrary(this._lib) {
    _version = _lib.lookupFunction<ffi.Uint32 Function(), int Function()>(
      'tinyasr_version',
    );
    _load = _lib
        .lookupFunction<
          ffi.Pointer<ffi.Void> Function(
            ffi.Pointer<ffi.Uint8>,
            ffi.Size,
            ffi.Pointer<ffi.Uint8>,
            ffi.Size,
            ffi.Pointer<Utf8>,
            ffi.Size,
          ),
          ffi.Pointer<ffi.Void> Function(
            ffi.Pointer<ffi.Uint8>,
            int,
            ffi.Pointer<ffi.Uint8>,
            int,
            ffi.Pointer<Utf8>,
            int,
          )
        >('tinyasr_load');
    _free = _lib
        .lookupFunction<
          ffi.Void Function(ffi.Pointer<ffi.Void>),
          void Function(ffi.Pointer<ffi.Void>)
        >('tinyasr_free');
    _setThreads = _lib
        .lookupFunction<
          ffi.Void Function(ffi.Pointer<ffi.Void>, ffi.Uint32),
          void Function(ffi.Pointer<ffi.Void>, int)
        >('tinyasr_set_threads');
    _sessionNew = _lib
        .lookupFunction<
          ffi.Pointer<ffi.Void> Function(
            ffi.Pointer<ffi.Void>,
            ffi.Pointer<Utf8>,
            ffi.Pointer<Utf8>,
            ffi.Pointer<ffi.Void>,
            ffi.Uint32,
            ffi.Int32,
          ),
          ffi.Pointer<ffi.Void> Function(
            ffi.Pointer<ffi.Void>,
            ffi.Pointer<Utf8>,
            ffi.Pointer<Utf8>,
            ffi.Pointer<ffi.Void>,
            int,
            int,
          )
        >('tinyasr_session_new');
    _sessionPush = _lib
        .lookupFunction<
          ffi.Pointer<Utf8> Function(
            ffi.Pointer<ffi.Void>,
            ffi.Pointer<ffi.Float>,
            ffi.Size,
          ),
          ffi.Pointer<Utf8> Function(
            ffi.Pointer<ffi.Void>,
            ffi.Pointer<ffi.Float>,
            int,
          )
        >('tinyasr_session_push');
    _sessionFinish = _lib
        .lookupFunction<
          ffi.Pointer<Utf8> Function(ffi.Pointer<ffi.Void>),
          ffi.Pointer<Utf8> Function(ffi.Pointer<ffi.Void>)
        >('tinyasr_session_finish');
    _sessionSetContext = _lib
        .lookupFunction<
          ffi.Void Function(
            ffi.Pointer<ffi.Void>,
            ffi.Pointer<Utf8>,
            ffi.Pointer<Utf8>,
            ffi.Pointer<Utf8>,
            ffi.Float,
          ),
          void Function(
            ffi.Pointer<ffi.Void>,
            ffi.Pointer<Utf8>,
            ffi.Pointer<Utf8>,
            ffi.Pointer<Utf8>,
            double,
          )
        >('tinyasr_session_set_context');
    _sessionFree = _lib
        .lookupFunction<
          ffi.Void Function(ffi.Pointer<ffi.Void>),
          void Function(ffi.Pointer<ffi.Void>)
        >('tinyasr_session_free');
  }

  final ffi.DynamicLibrary _lib;
  late final int Function() _version;
  late final ffi.Pointer<ffi.Void> Function(
    ffi.Pointer<ffi.Uint8>,
    int,
    ffi.Pointer<ffi.Uint8>,
    int,
    ffi.Pointer<Utf8>,
    int,
  )
  _load;
  late final void Function(ffi.Pointer<ffi.Void>) _free;
  late final void Function(ffi.Pointer<ffi.Void>, int) _setThreads;
  late final ffi.Pointer<ffi.Void> Function(
    ffi.Pointer<ffi.Void>,
    ffi.Pointer<Utf8>,
    ffi.Pointer<Utf8>,
    ffi.Pointer<ffi.Void>,
    int,
    int,
  )
  _sessionNew;
  late final ffi.Pointer<Utf8> Function(
    ffi.Pointer<ffi.Void>,
    ffi.Pointer<ffi.Float>,
    int,
  )
  _sessionPush;
  late final ffi.Pointer<Utf8> Function(ffi.Pointer<ffi.Void>) _sessionFinish;
  late final void Function(
    ffi.Pointer<ffi.Void>,
    ffi.Pointer<Utf8>,
    ffi.Pointer<Utf8>,
    ffi.Pointer<Utf8>,
    double,
  )
  _sessionSetContext;
  late final void Function(ffi.Pointer<ffi.Void>) _sessionFree;

  static ffi.DynamicLibrary _openLibrary() {
    var last = ArgumentError('no library candidates');
    for (final candidate in libraryCandidates()) {
      try {
        return ffi.DynamicLibrary.open(candidate);
        // A missing candidate reports as ArgumentError; try the next one.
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
    const base = 'libtinyasr.so';
    // coverage:ignore-start
    if (!Platform.isLinux) return [base];
    // coverage:ignore-end
    final bundleLib = p.join(p.dirname(Platform.resolvedExecutable), 'lib');
    return [base, p.join(bundleLib, base)];
  }

  /// Library format/API version.
  int version() => _version();

  /// Loads uncompressed `.tzf` and Silero VAD `.onnx` bytes into native memory.
  /// Throws [TranscribeEngineException] on failure.
  ffi.Pointer<ffi.Void> loadModels(Uint8List asrBytes, Uint8List vadBytes) {
    final asrPtr = calloc<ffi.Uint8>(asrBytes.length);
    final vadPtr = calloc<ffi.Uint8>(vadBytes.length);
    const errCapacity = 256;
    final errPtr = calloc<ffi.Uint8>(errCapacity).cast<Utf8>();
    try {
      asrPtr.asTypedList(asrBytes.length).setAll(0, asrBytes);
      vadPtr.asTypedList(vadBytes.length).setAll(0, vadBytes);
      final models = _load(
        asrPtr,
        asrBytes.length,
        vadPtr,
        vadBytes.length,
        errPtr,
        errCapacity,
      );
      if (models == ffi.nullptr) {
        final message = errPtr.toDartString();
        throw TranscribeEngineException(
          message.isEmpty ? 'cannot load tinyasr models' : message,
        );
      }
      return models;
    } finally {
      calloc
        ..free(asrPtr)
        ..free(vadPtr)
        ..free(errPtr);
    }
  }

  /// Frees a loaded models handle. Safe on `nullptr`.
  void freeModels(ffi.Pointer<ffi.Void> models) {
    if (models != ffi.nullptr) {
      _free(models);
    }
  }

  /// Configures worker thread count on [models].
  void setThreads(ffi.Pointer<ffi.Void> models, int threads) {
    if (models != ffi.nullptr) {
      _setThreads(models, threads);
    }
  }

  /// Starts a live recognition session on [models].
  ffi.Pointer<ffi.Void> sessionNew(
    ffi.Pointer<ffi.Void> models, {
    String? langs,
    String? startLang,
    int beam = 0,
    bool lowCpu = false,
  }) {
    final langsPtr = langs != null && langs.isNotEmpty
        ? langs.toNativeUtf8()
        : ffi.nullptr;
    final startLangPtr = startLang != null && startLang.isNotEmpty
        ? startLang.toNativeUtf8()
        : ffi.nullptr;
    try {
      final session = _sessionNew(
        models,
        langsPtr,
        startLangPtr,
        ffi.nullptr,
        beam,
        lowCpu ? 1 : 0,
      );
      if (session == ffi.nullptr) {
        throw const TranscribeEngineException('cannot create tinyasr session');
      }
      return session;
    } finally {
      if (langsPtr != ffi.nullptr) calloc.free(langsPtr);
      if (startLangPtr != ffi.nullptr) calloc.free(startLangPtr);
    }
  }

  /// Feeds 16 kHz mono float32 PCM and returns the JSON array of events.
  String sessionPush(ffi.Pointer<ffi.Void> session, Float32List pcm) {
    final ptr = calloc<ffi.Float>(pcm.length);
    try {
      ptr.asTypedList(pcm.length).setAll(0, pcm);
      final out = _sessionPush(session, ptr, pcm.length);
      return out == ffi.nullptr ? '[]' : out.toDartString();
    } finally {
      calloc.free(ptr);
    }
  }

  /// Finishes the session and returns the final JSON array of events.
  String sessionFinish(ffi.Pointer<ffi.Void> session) {
    final out = _sessionFinish(session);
    return out == ffi.nullptr ? '[]' : out.toDartString();
  }

  /// Configures context biasing on [session] from raw text sources.
  /// Passing all null/empty strings clears biasing. `score <= 0` uses the
  /// library default (`1.3`).
  void sessionSetContext(
    ffi.Pointer<ffi.Void> session, {
    String? title,
    String? description,
    String? caption,
    double score = 0,
  }) {
    if (session == ffi.nullptr) return;
    final titlePtr = title != null && title.isNotEmpty
        ? title.toNativeUtf8()
        : ffi.nullptr;
    final descPtr = description != null && description.isNotEmpty
        ? description.toNativeUtf8()
        : ffi.nullptr;
    final captionPtr = caption != null && caption.isNotEmpty
        ? caption.toNativeUtf8()
        : ffi.nullptr;
    try {
      _sessionSetContext(session, titlePtr, descPtr, captionPtr, score);
    } finally {
      if (titlePtr != ffi.nullptr) calloc.free(titlePtr);
      if (descPtr != ffi.nullptr) calloc.free(descPtr);
      if (captionPtr != ffi.nullptr) calloc.free(captionPtr);
    }
  }

  /// Frees a session handle. Safe on `nullptr`.
  void sessionFree(ffi.Pointer<ffi.Void> session) {
    if (session != ffi.nullptr) {
      _sessionFree(session);
    }
  }
}
