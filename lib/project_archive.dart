import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';

/// Complete, versioned interchange envelope. The app adapter must snapshot all
/// project-owned collections into [state] and attachment bytes into [attachments].
class ProjectArchive {
  ProjectArchive({
    required this.projectId,
    required this.state,
    Map<String, Uint8List> attachments = const {},
    DateTime? exportedAt,
    this.appVersion = '2.4.0',
  })  : exportedAt = exportedAt ?? DateTime.now().toUtc(),
        attachments = Map.unmodifiable(attachments) {
    if (projectId.trim().isEmpty) {
      throw ArgumentError.value(projectId, 'projectId', 'must not be empty');
    }
  }

  static const format = 'mfplus-project-v2';
  static const schemaVersion = 2;
  static const int maxArchiveBytes = 192 * 1024 * 1024;
  static const int maxFiles = 512;
  static const int maxExpandedBytes = 384 * 1024 * 1024;
  static const int maxSingleAttachmentBytes = 128 * 1024 * 1024;

  final String projectId;
  final String appVersion;
  final DateTime exportedAt;

  /// Required keys include points, tracks, attributes, markerStyles, layers,
  /// recordedFeatures, georeferencing, calibration and settings.
  final Map<String, Object?> state;
  final Map<String, Uint8List> attachments;

  Map<String, Object?> toManifest() => {
        'format': format,
        'schemaVersion': schemaVersion,
        'appVersion': appVersion,
        'exportedAt': exportedAt.toIso8601String(),
        'projectId': projectId,
        'state': state,
        'attachments': attachments.keys.toList()..sort(),
      };

  /// [encode] on a background isolate so large backups do not freeze the UI.
  Future<Uint8List> encodeOffThread() => Isolate.run(encode);

  /// Refuses to write anything [decode] would later reject.
  Uint8List encode() {
    if (attachments.length > maxFiles - 1) {
      throw const FormatException('Too many attachments for one backup');
    }
    var total = 0;
    for (final entry in attachments.entries) {
      total += entry.value.length;
      if (entry.value.length > maxSingleAttachmentBytes) {
        throw FormatException('Attachment too large to back up: ${entry.key}');
      }
    }
    final archive = Archive();
    final manifest = utf8.encode(jsonEncode(toManifest()));
    archive.addFile(ArchiveFile('manifest.json', manifest.length, manifest));
    for (final entry in attachments.entries) {
      final name = _safeAttachmentName(entry.key);
      archive.addFile(
          ArchiveFile('attachments/$name', entry.value.length, entry.value));
    }
    final encoded = ZipEncoder().encode(archive);
    if (encoded == null) {
      throw StateError('Project archive ZIP encoding failed');
    }
    total += manifest.length;
    if (encoded.length > maxArchiveBytes ||
        total > maxExpandedBytes ||
        total > encoded.length * 200) {
      throw const FormatException('Project is too large to back up safely');
    }
    return Uint8List.fromList(encoded);
  }

  static ProjectArchive decode(List<int> bytes) {
    if (bytes.length > maxArchiveBytes) {
      throw const FormatException('Project archive exceeds 192 MiB limit');
    }
    final decoded = ZipDecoder().decodeBytes(bytes, verify: true);
    if (decoded.files.length > maxFiles) {
      throw const FormatException('Project archive contains too many files');
    }
    var expandedBytes = 0;
    final zipNames = <String>{};
    for (final entry in decoded.files) {
      if (!zipNames.add(entry.name.toLowerCase()))
        throw FormatException('Duplicate ZIP entry: ${entry.name}');
      if (entry.isFile) {
        expandedBytes += entry.size;
        if (entry.size > maxSingleAttachmentBytes ||
            expandedBytes > maxExpandedBytes) {
          throw const FormatException(
              'Project archive expanded size limit exceeded');
        }
      }
    }
    if (expandedBytes > bytes.length * 200) {
      throw const FormatException(
          'Project archive compression ratio is excessive');
    }
    final file = decoded.findFile('manifest.json');
    if (file == null) throw const FormatException('Archive manifest missing');
    final raw = jsonDecode(utf8.decode(file.content as List<int>));
    if (raw is! Map<String, dynamic>) {
      throw const FormatException('Invalid archive manifest');
    }
    if (raw['format'] != format || raw['schemaVersion'] != schemaVersion) {
      throw FormatException('Unsupported project archive format/version: '
          '${raw['format']} / ${raw['schemaVersion']}');
    }
    final state = raw['state'];
    if (state is! Map<String, dynamic>) {
      throw const FormatException('Project state is missing or invalid');
    }
    final names = raw['attachments'];
    if (names is! List)
      throw const FormatException('Attachment manifest invalid');
    if (names.length > maxFiles - 1)
      throw const FormatException('Too many attachments');
    final attachments = <String, Uint8List>{};
    final canonicalNames = <String>{};
    for (final item in names) {
      if (item is! String)
        throw const FormatException('Invalid attachment name');
      final safe = _safeAttachmentName(item);
      if (!canonicalNames.add(safe))
        throw FormatException('Duplicate attachment path: $safe');
      final attachment = decoded.findFile('attachments/$safe');
      if (attachment == null) {
        throw FormatException('Missing attachment: $safe');
      }
      attachments[safe] = Uint8List.fromList(attachment.content as List<int>);
    }
    return ProjectArchive(
      projectId: raw['projectId'] as String? ?? '',
      appVersion: raw['appVersion'] as String? ?? 'unknown',
      exportedAt:
          DateTime.tryParse(raw['exportedAt'] as String? ?? '')?.toUtc(),
      state: state,
      attachments: attachments,
    );
  }

  static String _safeAttachmentName(String name) {
    final normalized = name.replaceAll('\\', '/');
    final parts = normalized.split('/');
    if (normalized.isEmpty ||
        normalized.startsWith('/') ||
        RegExp(r'^[A-Za-z]:').hasMatch(normalized) ||
        parts.any((part) => part.isEmpty || part == '.' || part == '..') ||
        parts.any((part) => part.contains('\u0000'))) {
      throw FormatException('Unsafe attachment path: $name');
    }
    return normalized;
  }
}

/// Serializes writes and coalesces bursts. Snapshot creation occurs before the
/// first await; callers supply immutable/copy-on-write snapshots.
class RevisionSaveQueue<T> {
  RevisionSaveQueue(this._write);
  final Future<void> Function(T snapshot, int revision) _write;
  Future<void> _tail = Future<void>.value();
  int _revision = 0;
  int _committedRevision = 0;

  int get revision => _revision;
  int get committedRevision => _committedRevision;

  Future<void> save(T snapshot) {
    final revision = ++_revision;
    final completer = Completer<void>();
    _tail = _tail.then((_) async {
      if (revision <= _committedRevision) return;
      try {
        await _write(snapshot, revision);
        if (revision > _committedRevision) _committedRevision = revision;
        completer.complete();
      } catch (error, stack) {
        completer.completeError(error, stack);
      }
    });
    return completer.future;
  }
}
