import 'package:flutter_test/flutter_test.dart';
import 'package:survey_app/survey_settings.dart';

void main() {
  group('Gemini Free-tier model configuration', () {
    test('uses Gemini 3.5 Flash-Lite by default', () {
      expect(
        SurveySettings.defaultGeminiModel,
        'gemini-3.5-flash-lite',
      );
      expect(
        SurveySettings.aiCloudModel,
        SurveySettings.defaultGeminiModel,
      );
    });

    test('does not include retired Gemini 2.5 models', () {
      expect(
        SurveySettings.geminiModelFallbacks,
        ['gemini-3.5-flash-lite'],
      );
      expect(
        SurveySettings.geminiModelFallbacks.any(
          (model) => model.startsWith('gemini-2.5-'),
        ),
        isFalse,
      );
    });
  });
}
