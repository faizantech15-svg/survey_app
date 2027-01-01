import 'package:shared_preferences/shared_preferences.dart';

import 'project_archive.dart';

/// v2 JSON keeps the project under `state`; older exports keep it at the top.
Map<Object?, Object?> projectJsonBody(Map<Object?, Object?> decoded) {
  final state = decoded['state'];
  final Map<Object?, Object?> body =
      decoded['format'] == ProjectArchive.format && state is Map
          ? state
          : decoded;
  if (body['points'] is! List) {
    throw const FormatException('Project JSON has no points list.');
  }
  return body;
}

/// Stores one value with the setter that matches its type.
Future<void> writePref(
    SharedPreferences prefs, String key, Object? value) async {
  switch (value) {
    case final String v:
      await prefs.setString(key, v);
    case final bool v:
      await prefs.setBool(key, v);
    case final int v:
      await prefs.setInt(key, v);
    case final double v:
      await prefs.setDouble(key, v);
    case final List<Object?> v when v.every((e) => e is String):
      await prefs.setStringList(key, v.cast<String>().toList());
  }
}

Map<String, Object> snapshotPrefs(SharedPreferences prefs) {
  final out = <String, Object>{};
  for (final key in prefs.getKeys()) {
    final value = prefs.get(key);
    if (value != null) {
      out[key] = value is List ? List<String>.from(value) : value;
    }
  }
  return out;
}

/// Puts preferences back exactly as they were when [before] was taken.
Future<void> rollbackPrefs(
    SharedPreferences prefs, Map<String, Object> before) async {
  for (final key in prefs.getKeys().toList()) {
    if (!before.containsKey(key)) await prefs.remove(key);
  }
  for (final entry in before.entries) {
    await writePref(prefs, entry.key, entry.value);
  }
}
