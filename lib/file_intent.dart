import 'dart:async';

import 'package:flutter/services.dart';

/// Files handed to the app by Android "Open with" / "Share".
class FileIntent {
  static const MethodChannel _channel =
      MethodChannel('com.mfplus.survey/file_intent');

  static void listen(Future<void> Function() onReady) {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'filesReady') unawaited(onReady());
    });
  }

  static void stop() => _channel.setMethodCallHandler(null);

  /// Returns and clears the files waiting on the Android side. Each entry has
  /// `name` plus either `path` or `error`.
  static Future<List<Map<String, String>>> takePending() async {
    try {
      final raw = await _channel.invokeListMethod<Object?>('takePending');
      return [
        for (final item in raw ?? const <Object?>[])
          if (item is Map) Map<String, String>.from(item),
      ];
    } on MissingPluginException {
      return const [];
    } on PlatformException {
      return const [];
    }
  }
}
