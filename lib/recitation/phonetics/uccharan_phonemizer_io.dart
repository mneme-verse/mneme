import 'dart:ffi' as ffi;
import 'dart:typed_data';

import 'package:mneme/recitation/cross_script_phonetics.dart';
import 'package:mneme/recitation/phonetics/uccharan_bindings.dart';

/// Default Apache-2.0 language packs loaded lazily on web.
const List<String> defaultWebUccharanPacks = [
  'en-us',
  'fr',
  'de',
  'it',
  'pt',
  'cs',
  'hu',
  'nb',
  'pl',
  'nl',
  'sv',
];

/// Native FFI [Phonemizer] backed by `libuccharan.so`.
class UccharanPhonemizer implements Phonemizer {
  /// Opens `uccharan` and allocates a native phonemizer handle.
  UccharanPhonemizer({UccharanBindings Function()? open})
    : _bindings = (open ?? UccharanBindings.new)() {
    _handle = _bindings.create();
  }

  final UccharanBindings _bindings;
  ffi.Pointer<ffi.Void> _handle = ffi.nullptr;
  var _disposed = false;

  /// Creates a phonemizer when `libuccharan.so` is available, or returns
  /// `null` without crashing when the native library is absent.
  static UccharanPhonemizer? tryCreate({UccharanBindings Function()? open}) {
    try {
      return UccharanPhonemizer(open: open);
      // Missing native libraries report as ArgumentError.
      // ignore: avoid_catching_errors
    } on ArgumentError {
      return null;
    }
  }

  @override
  bool get isAvailable => !_disposed && _handle != ffi.nullptr;

  @override
  Future<void> prepare({
    List<String> languages = defaultWebUccharanPacks,
  }) async {}

  /// Loads an optional `.ucd` language pack into the native handle.
  bool loadPack(Uint8List bytes) {
    if (!isAvailable) return false;
    return _bindings.loadPack(_handle, bytes);
  }

  @override
  String? phonemize(String text, String lang) {
    if (!isAvailable || text.isEmpty || lang.isEmpty) return null;
    return _bindings.phonemize(_handle, text, lang);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _bindings.free(_handle);
    _handle = ffi.nullptr;
  }
}
