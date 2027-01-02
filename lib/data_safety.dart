import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

bool inBihar(double lat, double lon) =>
    lat >= 24.2 && lat <= 27.6 && lon >= 83.3 && lon <= 88.3;

/// Affine is accepted without reflection and within practical scan tolerances.
bool affineAcceptable(double m11, double m12, double m21, double m22) {
  final determinant = m11 * m22 - m12 * m21;
  if (!determinant.isFinite || determinant <= 0) return false;
  final sx = math.sqrt(m11 * m11 + m21 * m21);
  final sy = math.sqrt(m12 * m12 + m22 * m22);
  if (!sx.isFinite || !sy.isFinite || sx == 0 || sy == 0) return false;
  final skew = ((m11 * m12 + m21 * m22) / (sx * sy)).abs(); // cos(axis angle)
  return skew < 0.25 && math.max(sx, sy) / math.min(sx, sy) < 1.35;
}

/// Copies [source] into [dir] under a content-hashed name and returns it, so
/// an updated map with the same file name never reuses the old copy.
Future<String> storeByContent(String source, String dir) => Isolate.run(() {
      final input = File(source).openSync();
      try {
        final buffer = Uint8List(1 << 16);
        var hash = 0xcbf29ce484222325; // FNV-1a 64
        for (var n = input.readIntoSync(buffer);
            n > 0;
            n = input.readIntoSync(buffer)) {
          for (var i = 0; i < n; i++) {
            hash = (hash ^ buffer[i]) * 0x100000001b3;
          }
        }
        final name = source.split('/').last;
        final dot = name.lastIndexOf('.');
        final stem = (dot > 0 ? name.substring(0, dot) : name)
            .replaceAll(RegExp(r'_h[0-9a-f]{16}$'), '');
        final ext = dot > 0 ? name.substring(dot) : '';
        final tag =
            (hash & 0x7fffffffffffffff).toRadixString(16).padLeft(16, '0');
        final dest = '$dir/${stem}_h$tag$ext';
        if (!File(dest).existsSync()) {
          Directory(dir).createSync(recursive: true);
          final tmp = '$dest.tmp';
          File(source).copySync(tmp);
          File(tmp).renameSync(dest);
        }
        return dest;
      } finally {
        input.closeSync();
      }
    });

/// Append-only, flushed-per-record journal for recording sessions.
class Journal {
  static String? dir;

  static File? _file(String project) => dir == null
      ? null
      : File('$dir/journal_${project.replaceAll(RegExp(r'[\\/]'), '_')}.jsonl');

  static void append(String project, Map<String, Object?> record) {
    try {
      // Leading newline isolates any half-written previous line.
      _file(project)?.writeAsStringSync('\n${jsonEncode(record)}',
          mode: FileMode.append, flush: true);
    } on FileSystemException catch (_) {}
  }

  static int length(String project) {
    final f = _file(project);
    return f != null && f.existsSync() ? f.lengthSync() : 0;
  }

  static void clearIfUnchanged(String project, int size) {
    if (size > 0 && length(project) == size) _file(project)!.deleteSync();
  }

  static void delete(String project) {
    final f = _file(project);
    if (f != null && f.existsSync()) f.deleteSync();
  }

  static List<Map<String, dynamic>> read(String project) {
    final out = <Map<String, dynamic>>[];
    if (length(project) == 0) return out;
    final text =
        utf8.decode(_file(project)!.readAsBytesSync(), allowMalformed: true);
    for (final line in text.split('\n')) {
      try {
        final value = jsonDecode(line);
        if (value is Map<String, dynamic>) out.add(value);
      } on FormatException catch (_) {}
    }
    return out;
  }
}
