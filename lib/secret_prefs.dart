import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Credentials live in the Android Keystore. A legacy plaintext preference is
/// removed only after the secure write has succeeded.
class SecretPrefs {
  static const FlutterSecureStorage _store = FlutterSecureStorage();

  static Future<String?> read(SharedPreferences prefs, String key) async {
    final legacy = prefs.getString(key);
    if (legacy != null) {
      await write(prefs, key, legacy);
      return legacy;
    }
    try {
      return await _store.read(key: key);
    } catch (_) {
      return null;
    }
  }

  static Future<void> write(
      SharedPreferences prefs, String key, String value) async {
    try {
      await _store.write(key: key, value: value);
      await prefs.remove(key);
    } catch (_) {
      // Keystore unavailable: keep the value rather than lose it.
      await prefs.setString(key, value);
    }
  }
}
