import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:survey_app/project_archive.dart';
import 'package:survey_app/project_restore.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('old v1 JSON and v2 JSON both give their points', () {
    final v1 = jsonDecode('{"format":"mfplus-project-v1","points":[1,2]}');
    final v2 = jsonDecode(
        '{"format":"mfplus-project-v2","state":{"points":[3]}}');
    expect(projectJsonBody(v1 as Map)['points'], [1, 2]);
    expect(projectJsonBody(v2 as Map)['points'], [3]);
    expect(() => projectJsonBody({'name': 'x'}), throwsFormatException);
  });

  test('settings from a v2 ZIP are written with their types', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final zip = ProjectArchive(projectId: 'A', state: {
      'points': <Object>[],
      'settings': {
        'locked_A': true,
        'pin_A': ['x', 'y'],
        'cal_de_A': 1.5,
      },
    }).encode();
    final settings = ProjectArchive.decode(zip).state['settings'] as Map;
    for (final entry in settings.entries) {
      await writePref(prefs, entry.key as String, entry.value);
    }
    expect(prefs.getBool('locked_A'), true);
    expect(prefs.getStringList('pin_A'), ['x', 'y']);
    expect(prefs.getDouble('cal_de_A'), 1.5);
  });

  test('a failed restore can be rolled back', () async {
    SharedPreferences.setMockInitialValues({
      'pts_A': 'old',
      'list': <String>['a'],
    });
    final prefs = await SharedPreferences.getInstance();
    final before = snapshotPrefs(prefs);
    await writePref(prefs, 'pts_A', 'half');
    await writePref(prefs, 'list', <String>['b']);
    await writePref(prefs, 'pts_B', 'new');
    await rollbackPrefs(prefs, before);
    expect(prefs.getString('pts_A'), 'old');
    expect(prefs.getStringList('list'), ['a']);
    expect(prefs.containsKey('pts_B'), false);
  });
}
