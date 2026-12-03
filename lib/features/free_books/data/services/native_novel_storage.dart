import 'dart:convert';
import 'dart:io';

import 'package:mekuru/core/utils/atomic_file.dart';
import 'package:mekuru/features/free_books/data/services/novel_browse_service.dart';
import 'package:path/path.dart' as p;

/// Compact local cache for native web-novel reading. Only chapters the user
/// opens are saved; the remote book is never mirrored in advance.
class NativeNovelStorage {
  static const maxManifestBytes = 8 * 1024 * 1024;
  static const maxEpisodeBytes = 4 * 1024 * 1024;

  static Future<Map<String, dynamic>> readManifest(String path) async {
    final file = File(path);
    if (!await file.exists() || await file.length() > maxManifestBytes) {
      throw const FormatException('小説データが見つからないか大きすぎます');
    }
    final decoded = jsonDecode(await file.readAsString());
    if (decoded is! Map) throw const FormatException('小説データが不正です');
    final map = Map<String, dynamic>.from(decoded);
    final site = map['site'];
    final id = map['workId'];
    if ((site != 'kakuyomu' && site != 'narou') ||
        id is! String ||
        !RegExp(r'^[a-zA-Z0-9_-]{1,64}$').hasMatch(id)) {
      throw const FormatException('小説データが不正です');
    }
    return map;
  }

  static Future<void> writeManifest(
    String path,
    Map<String, dynamic> manifest,
  ) async {
    final bytes = utf8.encode(jsonEncode(manifest));
    if (bytes.length > maxManifestBytes) {
      throw const FormatException('小説の目次が大きすぎます');
    }
    await writeBytesAtomic(File(path), bytes);
  }

  static Future<NovelEpisodeText?> readEpisode(
    String manifestPath,
    String episodeId,
  ) async {
    if (!RegExp(r'^[0-9]+$').hasMatch(episodeId)) return null;
    final file = File(_episodePath(manifestPath, episodeId));
    if (!await file.exists()) return null;
    if (await file.length() > maxEpisodeBytes) {
      throw const FormatException('保存済みエピソードが大きすぎます');
    }
    final decoded = jsonDecode(await file.readAsString());
    if (decoded is! Map ||
        decoded['title'] is! String ||
        decoded['body'] is! String) {
      throw const FormatException('保存済みエピソードが不正です');
    }
    return NovelEpisodeText(
      title: decoded['title'] as String,
      body: decoded['body'] as String,
    );
  }

  static Future<void> writeEpisode(
    String manifestPath,
    String episodeId,
    NovelEpisodeText episode,
  ) async {
    if (!RegExp(r'^[0-9]+$').hasMatch(episodeId)) {
      throw ArgumentError.value(episodeId, 'episodeId');
    }
    final bytes = utf8.encode(
      jsonEncode({'title': episode.title, 'body': episode.body}),
    );
    if (bytes.length > maxEpisodeBytes) {
      throw const FormatException('エピソードが大きすぎます');
    }
    final file = File(_episodePath(manifestPath, episodeId));
    await file.parent.create(recursive: true);
    await writeBytesAtomic(file, bytes);
  }

  static String _episodePath(String manifestPath, String episodeId) =>
      p.join(p.dirname(manifestPath), 'novel_episodes', '$episodeId.json');
}
