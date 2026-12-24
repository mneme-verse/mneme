import 'dart:ffi' as ffi;
import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

/// Raw Dart FFI bindings for the `uccharan` C API (`uccharan.h`).
class UccharanBindings {
  /// Loads `libuccharan.so` from [libraryCandidates].
  UccharanBindings() : this.fromLibrary(openLibrary());

  /// Binds entry points from an already-opened library (tests).
  UccharanBindings.fromLibrary(this._lib) {
    _version = _lib
        .lookupFunction<
          ffi.Pointer<Utf8> Function(),
          ffi.Pointer<Utf8> Function()
        >('uccharan_version');
    _lastError = _lib
        .lookupFunction<
          ffi.Pointer<Utf8> Function(),
          ffi.Pointer<Utf8> Function()
        >('uccharan_last_error');
    _new = _lib
        .lookupFunction<
          ffi.Pointer<ffi.Void> Function(),
          ffi.Pointer<ffi.Void> Function()
        >('uccharan_new');
    _free = _lib
        .lookupFunction<
          ffi.Void Function(ffi.Pointer<ffi.Void>),
          void Function(ffi.Pointer<ffi.Void>)
        >('uccharan_free');
    _loadPack = _lib
        .lookupFunction<
          ffi.Int32 Function(
            ffi.Pointer<ffi.Void>,
            ffi.Pointer<ffi.Uint8>,
            ffi.Size,
          ),
          int Function(ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Uint8>, int)
        >('uccharan_load_pack');
    _phonemize = _lib
        .lookupFunction<
          ffi.Pointer<Utf8> Function(
            ffi.Pointer<ffi.Void>,
            ffi.Pointer<Utf8>,
            ffi.Pointer<Utf8>,
            ffi.Pointer<Utf8>,
            ffi.Uint32,
          ),
          ffi.Pointer<Utf8> Function(
            ffi.Pointer<ffi.Void>,
            ffi.Pointer<Utf8>,
            ffi.Pointer<Utf8>,
            ffi.Pointer<Utf8>,
            int,
          )
        >('uccharan_phonemize');
    _stringFree = _lib
        .lookupFunction<
          ffi.Void Function(ffi.Pointer<Utf8>),
          void Function(ffi.Pointer<Utf8>)
        >('uccharan_string_free');
  }

  /// Use `uccharan`'s improved pronunciation mode (actual spoken forms).
  static const int flagImproved = 1;

  /// Omit clause punctuation from `espeak-ipa` output.
  static const int flagNoPunctuation = 16;

  final ffi.DynamicLibrary _lib;
  late final ffi.Pointer<Utf8> Function() _version;
  late final ffi.Pointer<Utf8> Function() _lastError;
  late final ffi.Pointer<ffi.Void> Function() _new;
  late final void Function(ffi.Pointer<ffi.Void>) _free;
  late final int Function(ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Uint8>, int)
  _loadPack;
  late final ffi.Pointer<Utf8> Function(
    ffi.Pointer<ffi.Void>,
    ffi.Pointer<Utf8>,
    ffi.Pointer<Utf8>,
    ffi.Pointer<Utf8>,
    int,
  )
  _phonemize;
  late final void Function(ffi.Pointer<Utf8>) _stringFree;

  /// Opens the first loadable library from [candidates] (defaults to
  /// [libraryCandidates]). Throws [ArgumentError] if none can be opened.
  static ffi.DynamicLibrary openLibrary({List<String>? candidates}) {
    var last = ArgumentError('no library candidates');
    for (final candidate in candidates ?? libraryCandidates()) {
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

  /// Library locations in probe order: platform path first, then the Flutter
  /// Linux bundle `lib` directory beside the executable.
  static List<String> libraryCandidates() {
    const base = 'libuccharan.so';
    // coverage:ignore-start
    if (!Platform.isLinux) return [base];
    // coverage:ignore-end
    final bundleLib = p.join(p.dirname(Platform.resolvedExecutable), 'lib');
    return [base, p.join(bundleLib, base)];
  }

  /// Library version string (e.g. `"1.2.2"`).
  String version() => _version().toDartString();

  /// Last thread-local error reported by `uccharan`, or empty string.
  String lastError() => _lastError().toDartString();

  /// Creates a new phonemizer handle with embedded language data.
  ffi.Pointer<ffi.Void> create() => _new();

  /// Frees a phonemizer handle. Safe on `nullptr`.
  void free(ffi.Pointer<ffi.Void> handle) {
    if (handle != ffi.nullptr) _free(handle);
  }

  /// Loads a `.ucd` language pack into [handle]. Returns `true` on success.
  bool loadPack(ffi.Pointer<ffi.Void> handle, Uint8List bytes) {
    if (handle == ffi.nullptr || bytes.isEmpty) return false;
    final ptr = calloc<ffi.Uint8>(bytes.length);
    try {
      ptr.asTypedList(bytes.length).setAll(0, bytes);
      return _loadPack(handle, ptr, bytes.length) == 0;
    } finally {
      calloc.free(ptr);
    }
  }

  /// Phonemizes [text] in [lang] and returns IPA, or `null` on error.
  String? phonemize(
    ffi.Pointer<ffi.Void> handle,
    String text,
    String lang, {
    String profile = 'espeak-ipa',
    int flags = flagImproved | flagNoPunctuation,
  }) {
    if (handle == ffi.nullptr || text.isEmpty || lang.isEmpty) return null;
    final textPtr = text.toNativeUtf8();
    final langPtr = lang.toNativeUtf8();
    final profilePtr = profile.toNativeUtf8();
    ffi.Pointer<Utf8> out = ffi.nullptr;
    try {
      out = _phonemize(handle, textPtr, langPtr, profilePtr, flags);
      if (out == ffi.nullptr) return null;
      final value = out.toDartString().trim();
      return value.isEmpty ? null : value;
    } finally {
      if (out != ffi.nullptr) _stringFree(out);
      calloc
        ..free(textPtr)
        ..free(langPtr)
        ..free(profilePtr);
    }
  }
}
