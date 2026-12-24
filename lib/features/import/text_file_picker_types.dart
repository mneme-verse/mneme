import 'dart:typed_data';

/// Raw file payload selected by the user from device or browser storage.
class PickedTextFile {
  const PickedTextFile({required this.fileName, required this.bytes});

  final String fileName;
  final Uint8List bytes;
}
