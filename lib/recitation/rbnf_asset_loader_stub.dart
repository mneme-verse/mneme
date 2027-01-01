import 'dart:io';

/// Default RBNF asset loader for standalone pure-Dart CLI environments.
Future<String> Function(String assetPath) get defaultRbnfAssetLoader =>
    (assetPath) => File(assetPath).readAsString();
