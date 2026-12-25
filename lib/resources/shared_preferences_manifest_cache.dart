import 'package:mneme/resources/corpus_manifest.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// [CorpusManifestCache] backed by [SharedPreferences]. Storage errors are
/// ignored so restricted browser modes never break manifest loading.
class SharedPreferencesManifestCache implements CorpusManifestCache {
  const SharedPreferencesManifestCache();

  @override
  Future<String?> read(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString(key);
    } on Object {
      return null;
    }
  }

  @override
  Future<void> write(String key, String value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, value);
    } on Object {
      // Ignore storage quota or platform channel failures.
    }
  }
}
