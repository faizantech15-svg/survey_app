import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

/// Result of a save into public storage.
class SavedExport {
  const SavedExport({
    required this.displayPath,
    required this.sharePath,
    required this.isPublic,
  });

  /// Human readable location, e.g. `/storage/emulated/0/Documents/MF_PLUS/x.csv`.
  final String displayPath;

  /// A plain file the Share sheet can always read (app cache copy).
  final String sharePath;

  /// true  = saved in `Documents/MF_PLUS` (survives app update AND uninstall).
  /// false = fallback inside the app's own folder (deleted on uninstall).
  final bool isPublic;
}

/// Saves survey exports to the public `Documents/MF_PLUS` folder.
///
/// * Android 10+ (API 29+): MediaStore, no storage permission needed.
/// * Android 9 and below: `Documents/MF_PLUS` via the legacy path, which asks
///   for the storage permission once.
/// * Anything else fails -> falls back to the app folder so an export never
///   silently disappears (the caller is told via [SavedExport.isPublic]).
class PublicStorage {
  PublicStorage._();

  static const MethodChannel _channel = MethodChannel('mfplus/storage');
  static const String folder = 'MF_PLUS';

  static String mimeFor(String fileName) {
    final n = fileName.toLowerCase();
    if (n.endsWith('.csv')) return 'text/csv';
    if (n.endsWith('.json')) return 'application/json';
    if (n.endsWith('.kml')) return 'application/vnd.google-earth.kml+xml';
    // dxf / geojson have no registered Android MIME type: use the generic
    // type so MediaStore keeps the file name exactly as given.
    return 'application/octet-stream';
  }

  static Future<SavedExport> saveText(String fileName, String content) =>
      saveBytes(fileName, Uint8List.fromList(utf8.encode(content)));

  static Future<SavedExport> saveBytes(String fileName, Uint8List bytes,
      {String? mime}) async {
    final safeName = fileName.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');

    // Cache copy used for the Share sheet (always readable by share_plus).
    final tmp = await getTemporaryDirectory();
    final shareDir = Directory('${tmp.path}/mfplus_share');
    await shareDir.create(recursive: true);
    final shareFile = File('${shareDir.path}/$safeName');
    await shareFile.writeAsBytes(bytes, flush: true);

    final args = <String, Object?>{
      'name': safeName,
      'bytes': bytes,
      'mime': mime ?? mimeFor(safeName),
      'folder': folder,
    };

    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final path = await _channel.invokeMethod<String>('saveFile', args);
        if (path != null && path.isNotEmpty) {
          return SavedExport(
            displayPath: path,
            sharePath: shareFile.path,
            isPublic: true,
          );
        }
        break;
      } on PlatformException catch (e) {
        // Android 9 and below: ask for storage once, then retry.
        if (e.code == 'STORAGE_PERMISSION' && attempt == 0) {
          final status = await Permission.storage.request();
          if (status.isGranted) continue;
        }
        break;
      } on MissingPluginException {
        break;
      } catch (_) {
        break;
      }
    }

    // Fallback: app-specific storage (NOT preserved on uninstall).
    final dir = await getExternalStorageDirectory() ??
        await getApplicationDocumentsDirectory();
    final out = File('${dir.path}/$safeName');
    await out.writeAsBytes(bytes, flush: true);
    return SavedExport(
      displayPath: out.path,
      sharePath: shareFile.path,
      isPublic: false,
    );
  }
}
