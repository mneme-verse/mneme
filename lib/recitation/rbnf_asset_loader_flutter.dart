import 'package:flutter/services.dart';

/// Default RBNF asset loader backed by Flutter's [rootBundle].
Future<String> Function(String assetPath) get defaultRbnfAssetLoader =>
    rootBundle.loadString;
