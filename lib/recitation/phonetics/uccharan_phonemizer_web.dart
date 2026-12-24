// coverage:ignore-file
import 'dart:convert';
import 'dart:js_interop';

import 'package:mneme/recitation/cross_script_phonetics.dart';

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

@JS('MnemeUccharan.isAvailable')
external JSBoolean _jsIsAvailable();

@JS('MnemeUccharan.isReady')
external JSBoolean _jsIsReady();

@JS('MnemeUccharan.prepare')
external JSPromise<JSBoolean> _jsPrepare(JSString langsJson);

@JS('MnemeUccharan.phonemize')
external JSString? _jsPhonemize(JSString text, JSString lang);

/// Browser WASM [Phonemizer] backed by `web/uccharan/mneme_uccharan_bridge.js`.
class UccharanPhonemizer implements Phonemizer {
  UccharanPhonemizer();

  Future<void>? _prepareFuture;
  var _disposed = false;

  static UccharanPhonemizer? tryCreate() {
    try {
      return _jsIsAvailable().toDart ? UccharanPhonemizer() : null;
    } on Object {
      return null;
    }
  }

  @override
  bool get isAvailable => !_disposed && _jsIsReady().toDart;

  @override
  Future<void> prepare({List<String> languages = defaultWebUccharanPacks}) {
    if (_disposed) return Future<void>.value();
    return _prepareFuture ??= _runPrepare(languages);
  }

  Future<void> _runPrepare(List<String> languages) async {
    try {
      await _jsPrepare(jsonEncode(languages).toJS).toDart;
    } on Object {
      // Allow a subsequent retry if network or WASM init fails.
      _prepareFuture = null;
    }
  }

  @override
  String? phonemize(String text, String lang) {
    if (!isAvailable || text.isEmpty || lang.isEmpty) return null;
    final out = _jsPhonemize(text.toJS, lang.toJS);
    return out?.toDart;
  }

  @override
  void dispose() {
    _disposed = true;
  }
}
