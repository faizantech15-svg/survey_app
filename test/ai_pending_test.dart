import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:survey_app/ai_pending.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('queue survives a reload and keeps its project', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await savePendingAi(prefs, [
      const PendingAiTask(projectId: 'A', query: 'q', history: 'h'),
      PendingAiTask(
          projectId: 'B', query: 'map', history: '', snapshot: Uint8List(1)),
    ]);
    final loaded = loadPendingAi(prefs);
    expect(loaded, hasLength(1));
    expect(loaded.single.projectId, 'A');
  });

  test('damaged data gives an empty queue', () async {
    SharedPreferences.setMockInitialValues({aiPendingKey: '{bad'});
    final prefs = await SharedPreferences.getInstance();
    expect(loadPendingAi(prefs), isEmpty);
  });

  test('consent differs by project and provider', () {
    expect(aiConsentKey('A', 'sk-ant-x'), isNot(aiConsentKey('B', 'sk-ant-x')));
    expect(aiConsentKey('A', 'sk-ant-x'), isNot(aiConsentKey('A', 'sk-x')));
    expect(aiConsentKey('A', 'AIza-x'), contains('gemini'));
  });
}
