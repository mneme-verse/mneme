import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:mneme/resources/app_settings_launcher.dart';

/// Opens [url] via the Android `openExternalUrl` method channel handler.
Future<bool> openExternalUrlImpl(
  String url, {
  MethodChannel? channel,
  TargetPlatform? platform,
}) async {
  if ((platform ?? defaultTargetPlatform) != TargetPlatform.android) {
    return false;
  }
  final target = channel ?? defaultAppSettingsChannel;
  try {
    final opened = await target.invokeMethod<bool>('openExternalUrl', {
      'url': url,
    });
    return opened ?? false;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}
