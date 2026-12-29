import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Shared method channel used to invoke Android system helpers.
const MethodChannel defaultAppSettingsChannel = MethodChannel(
  'io.github.mneme_verse.mneme/import',
);

/// Whether the current platform supports opening the app's OS settings screen.
bool canOpenAppSettings({bool isWeb = kIsWeb, TargetPlatform? platform}) {
  if (isWeb) return false;
  return (platform ?? defaultTargetPlatform) == TargetPlatform.android;
}

/// Opens the system application details settings screen on Android.
///
/// Returns `false` when unsupported or when launching fails.
Future<bool> openSystemAppSettings({
  MethodChannel? channel,
  bool isWeb = kIsWeb,
  TargetPlatform? platform,
}) async {
  if (!canOpenAppSettings(isWeb: isWeb, platform: platform)) return false;
  final target = channel ?? defaultAppSettingsChannel;
  try {
    final opened = await target.invokeMethod<bool>('openAppSettings');
    return opened ?? false;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}
