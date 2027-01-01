import 'dart:convert';
import 'dart:typed_data';

import 'package:shared_preferences/shared_preferences.dart';

import 'survey_ai.dart';

/// A cloud question waiting for the network, tied to one project.
class PendingAiTask {
  const PendingAiTask({
    required this.projectId,
    required this.query,
    required this.history,
    this.group,
    this.snapshot,
  });

  final String projectId, query, history;
  final String? group;

  /// Map images stay in memory only, so these tasks are not written to disk.
  final Uint8List? snapshot;

  Map<String, Object?> toJson() => {
        'projectId': projectId,
        'query': query,
        'history': history,
        'group': group,
      };

  static PendingAiTask? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final p = raw['projectId'], q = raw['query'], h = raw['history'];
    final g = raw['group'];
    if (p is! String || q is! String || h is! String) return null;
    return PendingAiTask(
        projectId: p, query: q, history: h, group: g is String ? g : null);
  }
}

const String aiPendingKey = 'ai_pending_v1';

List<PendingAiTask> loadPendingAi(SharedPreferences prefs) {
  try {
    final raw = jsonDecode(prefs.getString(aiPendingKey) ?? '[]');
    if (raw is! List) return [];
    return raw
        .map(PendingAiTask.fromJson)
        .whereType<PendingAiTask>()
        .take(5)
        .toList();
  } on FormatException {
    return [];
  }
}

Future<void> savePendingAi(
        SharedPreferences prefs, List<PendingAiTask> tasks) =>
    prefs.setString(
        aiPendingKey,
        jsonEncode([
          for (final t in tasks)
            if (t.snapshot == null) t.toJson()
        ]));

/// Consent is separate for each project and each provider receiving data.
String aiConsentKey(String projectId, String apiKey) {
  final host = apiKey.startsWith('sk-') ? cloudAiUri(apiKey).host : 'gemini';
  return 'ai_consent_v2|$host|$projectId';
}
