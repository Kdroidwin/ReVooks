import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Small, disposable metadata and thumbnail cache for the Files tab.
/// Original books and image files are never written into this cache.
class FileBrowserCache {
  static const _maxDirectoryCacheBytes = 16 * 1024 * 1024;
  static const _maxDirectoryCacheFiles = 500;
  static const _maxThumbnailCacheBytes = 96 * 1024 * 1024;
  static const _maxThumbnailCacheFiles = 4000;
  static const _maxThumbnailFileBytes = 192 * 1024;

  Directory? _directory;
  int _thumbnailWritesSincePrune = 0;

  Future<Directory> _root() async {
    final existing = _directory;
    if (existing != null) return existing;
    final support = await getApplicationSupportDirectory();
    final directory = Directory(p.join(support.path, 'files_tab_cache'));
    await directory.create(recursive: true);
    _directory = directory;
    return directory;
  }

  String _hash(String value) => sha256.convert(utf8.encode(value)).toString();

  Future<File> _directoryFile(String path) async =>
      File(p.join((await _root()).path, 'directories', '${_hash(path)}.json'));

  Future<File> _thumbnailFile(FileBrowserEntryMetadata entry) async =>
      File(p.join((await _root()).path, 'thumbnails', '${entry.cacheKey}.jpg'));

  Future<FileBrowserDirectorySnapshot?> readDirectory(String path) async {
    try {
      final file = await _directoryFile(path);
      if (!await file.exists() || await file.length() > 2 * 1024 * 1024) {
        return null;
      }
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic> || decoded['path'] != path) {
        return null;
      }
      final values = decoded['entries'];
      if (values is! List) return null;
      final entries = values
          .whereType<Map<String, dynamic>>()
          .map(FileBrowserEntryMetadata.fromJson)
          .toList(growable: false);
      return FileBrowserDirectorySnapshot(
        path: path,
        entries: entries,
        truncated: decoded['truncated'] == true,
        scannedAtMs: decoded['scannedAtMs'] is int
            ? decoded['scannedAtMs'] as int
            : 0,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> writeDirectory(FileBrowserDirectorySnapshot snapshot) async {
    try {
      final file = await _directoryFile(snapshot.path);
      await file.parent.create(recursive: true);
      final payload = jsonEncode({
        'path': snapshot.path,
        'truncated': snapshot.truncated,
        'scannedAtMs': snapshot.scannedAtMs,
        'entries': snapshot.entries.map((entry) => entry.toJson()).toList(),
      });
      final bytes = utf8.encode(payload);
      if (bytes.length > 2 * 1024 * 1024) return;
      await _writeAtomically(file, bytes);
      await _prune(
        file.parent,
        _maxDirectoryCacheFiles,
        _maxDirectoryCacheBytes,
      );
    } catch (_) {
      // Browsing still works when there is not enough room for the cache.
    }
  }

  Future<List<int>?> readThumbnail(FileBrowserEntryMetadata entry) async {
    try {
      final file = await _thumbnailFile(entry);
      if (!await file.exists()) return null;
      final length = await file.length();
      if (length == 0 || length > _maxThumbnailFileBytes) return null;
      final bytes = await file.readAsBytes();
      if (bytes.length < 4 ||
          bytes[0] != 0xff ||
          bytes[1] != 0xd8 ||
          bytes[bytes.length - 2] != 0xff ||
          bytes[bytes.length - 1] != 0xd9) {
        await file.delete().catchError((_) => file);
        return null;
      }
      // Pruning uses modification time as LRU; touching a cache hit keeps
      // frequently viewed covers available across folder navigation.
      try {
        await file.setLastModified(DateTime.now());
      } catch (_) {
        // The cached bytes are still usable if the touch fails.
      }
      return bytes;
    } catch (_) {
      return null;
    }
  }

  Future<bool> writeThumbnail(
    FileBrowserEntryMetadata entry,
    List<int> thumbnailBytes,
  ) async {
    // Only bounded, recompressed JPEG thumbnails are accepted here.
    if (thumbnailBytes.isEmpty ||
        thumbnailBytes.length > _maxThumbnailFileBytes) {
      return false;
    }
    try {
      final file = await _thumbnailFile(entry);
      await file.parent.create(recursive: true);
      await _writeAtomically(file, thumbnailBytes);
      _thumbnailWritesSincePrune++;
      if (_thumbnailWritesSincePrune >= 12) {
        _thumbnailWritesSincePrune = 0;
        await _prune(
          file.parent,
          _maxThumbnailCacheFiles,
          _maxThumbnailCacheBytes,
        );
      }
      // Do not report a preview as loaded until the persistent copy can be
      // read back. This prevents an in-memory-only image from disappearing
      // when the user changes folders or restarts the app.
      return await readThumbnail(entry) != null;
    } catch (_) {
      // Thumbnails are optional; do not interrupt file browsing.
      return false;
    }
  }

  Future<void> _writeAtomically(File target, List<int> bytes) async {
    final temporary = File('${target.path}.tmp');
    await temporary.writeAsBytes(bytes, flush: true);
    try {
      // On Android/Linux, rename-over-existing is atomic, so readers see
      // either the old complete thumbnail or the new complete thumbnail.
      await temporary.rename(target.path);
    } on FileSystemException {
      // Some platforms refuse replacement; preserve the previous behavior
      // there while keeping the temp file in the same directory.
      if (!Platform.isWindows || !await target.exists()) rethrow;
      await target.delete();
      await temporary.rename(target.path);
    }
  }

  Future<void> _prune(Directory directory, int maxFiles, int maxBytes) async {
    try {
      if (!await directory.exists()) return;
      final files = <File>[];
      await for (final entity in directory.list(followLinks: false)) {
        if (entity is File &&
            (entity.path.endsWith('.json') || entity.path.endsWith('.jpg'))) {
          files.add(entity);
        } else if (entity is File && entity.path.endsWith('.tmp')) {
          await entity.delete().catchError((_) => entity);
        }
      }
      final stats = <({File file, int bytes, DateTime modified})>[];
      for (final file in files) {
        try {
          final stat = await file.stat();
          stats.add((file: file, bytes: stat.size, modified: stat.modified));
        } catch (_) {
          // Ignore a cache entry deleted by the OS while pruning.
        }
      }
      stats.sort((a, b) => a.modified.compareTo(b.modified));
      var totalBytes = stats.fold<int>(0, (sum, item) => sum + item.bytes);
      while (stats.length > maxFiles || totalBytes > maxBytes) {
        final oldest = stats.removeAt(0);
        totalBytes -= oldest.bytes;
        await oldest.file.delete().catchError((_) => oldest.file);
      }
    } catch (_) {
      // Cache maintenance is best-effort.
    }
  }
}

class FileBrowserEntryMetadata {
  const FileBrowserEntryMetadata({
    required this.path,
    required this.isDirectory,
    required this.length,
    required this.modifiedMs,
    required this.thumbnailRevision,
  });

  final String path;
  final bool isDirectory;
  final int length;
  final int modifiedMs;
  final int thumbnailRevision;

  String get cacheKey {
    final sourceVersion = isDirectory
        ? 'directory\n$thumbnailRevision'
        : 'file\n$length\n$modifiedMs';
    return sha256.convert(utf8.encode('$path\n$sourceVersion')).toString();
  }

  FileBrowserEntryMetadata withThumbnailRevision(int revision) =>
      FileBrowserEntryMetadata(
        path: path,
        isDirectory: isDirectory,
        length: length,
        modifiedMs: modifiedMs,
        thumbnailRevision: revision,
      );

  Map<String, Object> toJson() => {
    'path': path,
    'isDirectory': isDirectory,
    'length': length,
    'modifiedMs': modifiedMs,
    'thumbnailRevision': thumbnailRevision,
  };

  factory FileBrowserEntryMetadata.fromJson(Map<String, dynamic> json) {
    final path = json['path'];
    final isDirectory = json['isDirectory'];
    final length = json['length'];
    final modifiedMs = json['modifiedMs'];
    final thumbnailRevision = json['thumbnailRevision'];
    if (path is! String ||
        isDirectory is! bool ||
        length is! int ||
        modifiedMs is! int ||
        (thumbnailRevision != null && thumbnailRevision is! int)) {
      throw const FormatException('Invalid cached file entry.');
    }
    return FileBrowserEntryMetadata(
      path: path,
      isDirectory: isDirectory,
      length: length,
      modifiedMs: modifiedMs,
      thumbnailRevision: thumbnailRevision is int ? thumbnailRevision : 0,
    );
  }
}

class FileBrowserDirectorySnapshot {
  const FileBrowserDirectorySnapshot({
    required this.path,
    required this.entries,
    required this.truncated,
    required this.scannedAtMs,
  });

  final String path;
  final List<FileBrowserEntryMetadata> entries;
  final bool truncated;
  final int scannedAtMs;
}
