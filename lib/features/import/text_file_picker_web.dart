// coverage:ignore-file
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:mneme/features/import/text_file_picker_types.dart';

@JS('MnemeFilePicker.isAvailable')
external JSBoolean _jsIsAvailable();

@JS('MnemeFilePicker.pickTextFile')
external JSPromise<_JsPickedFile?> _jsPickTextFile();

extension type _JsPickedFile._(JSObject _) implements JSObject {
  external JSString get name;
  external JSUint8Array get bytes;
}

/// Opens a browser `<input type="file">` picker for `.txt` / `.md` files.
///
/// Returns `null` when the user cancels the dialog.
Future<PickedTextFile?> pickTextFile() async {
  try {
    if (!_jsIsAvailable().toDart) return null;
  } on Object catch (_) {
    return null;
  }
  final result = await _jsPickTextFile().toDart;
  if (result == null) return null;
  final name = result.name.toDart;
  final bytes = Uint8List.fromList(result.bytes.toDart);
  return PickedTextFile(fileName: name, bytes: bytes);
}
