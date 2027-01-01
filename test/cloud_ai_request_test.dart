import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:survey_app/survey_ai.dart';

void main() {
  test('each key goes to its own official endpoint', () {
    expect(cloudAiUri('sk-ant-x').toString(),
        'https://api.anthropic.com/v1/messages');
    expect(cloudAiUri('sk-proj-x').toString(),
        'https://api.openai.com/v1/chat/completions');
    expect(cloudAiUri('sk-or-x').toString(),
        'https://openrouter.ai/api/v1/chat/completions');
  });

  test('retired models are replaced', () {
    expect(cloudAiModel('sk-ant-x', 'claude-3-5-haiku-latest'),
        'claude-haiku-5-5');
    expect(cloudAiModel('sk-x', 'gpt-4o-mini'), 'gpt-6-luna');
    expect(cloudAiModel('sk-x', 'gemini-3.5-flash-lite'), 'gpt-6-luna');
    expect(cloudAiTokenField('sk-x'), 'max_completion_tokens');
    expect(cloudAiTokenField('sk-or-x'), 'max_tokens');
  });

  test('old hosts are gone and Gemini is kept', () {
    for (final path in ['lib/ai_copilot.dart', 'lib/survey_ai.dart']) {
      final src = File(path).readAsStringSync();
      expect(src, isNot(contains("'https://anthropic.com'")));
      expect(src, isNot(contains("'https://openai.com'")));
      expect(src, contains('generativelanguage.googleapis.com'));
    }
  });
}
