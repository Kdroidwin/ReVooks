import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:kindle_unpack/kindle_unpack.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// MOBI-derived Kindle formats the parser can convert to the EPUB reader.
/// `.prc` is included because Mobipocket books commonly use the Palm database
/// container with that extension.
const kindleBookExtensions = {'.mobi', '.prc', '.azw', '.azw3', '.kf8'};

/// Keep the full source, decompressed text, and generated EPUB well within
/// memory on phones while the parser runs in its worker isolate.
const kindleBookMaxBytes = 128 * 1024 * 1024;

bool isKindleBookPath(String path) =>
    kindleBookExtensions.contains(p.extension(path).toLowerCase());

/// Converts an external file into a disposable EPUB without copying the
/// original. Conversion runs in a worker isolate and writes its output to the
/// app cache, which callers should delete after reading/importing it.
Future<String> convertKindleFileToTemporaryEpub(String sourcePath) async {
  final source = File(sourcePath);
  final length = await source.length();
  if (length > kindleBookMaxBytes) {
    throw const FormatException('Kindle book exceeds the 128 MB size limit.');
  }
  final outputPath = await _newTemporaryEpubPath(sourcePath);
  try {
    await compute(_convertKindleFile, (sourcePath, outputPath));
    return outputPath;
  } catch (_) {
    await _deleteIfPresent(outputPath);
    rethrow;
  }
}

/// Converts bytes read through Android SAF directly to a temporary EPUB.
/// The source document is never staged as a second file.
Future<String> convertKindleBytesToTemporaryEpub(
  Uint8List sourceBytes, {
  required String sourceName,
  String? outputPath,
}) async {
  if (sourceBytes.length > kindleBookMaxBytes) {
    throw const FormatException('Kindle book exceeds the 128 MB size limit.');
  }
  final targetPath = outputPath ?? await _newTemporaryEpubPath(sourceName);
  try {
    await compute(_convertKindleBytes, (sourceBytes, targetPath));
    return targetPath;
  } catch (_) {
    await _deleteIfPresent(targetPath);
    rethrow;
  }
}

/// Returns parsed title and optional cover bytes for a linked local file.
/// The map and byte list are isolate-transferable values.
Future<Map<String, Object?>> readKindleMetadataFromFile(String path) async {
  if (await File(path).length() > kindleBookMaxBytes) {
    throw const FormatException('Kindle book exceeds the 128 MB size limit.');
  }
  return compute(_readKindleMetadataFromFile, path);
}

/// Returns parsed title and optional cover bytes for a linked SAF document.
Future<Map<String, Object?>> readKindleMetadataFromBytes(
  Uint8List bytes,
) async {
  if (bytes.length > kindleBookMaxBytes) {
    throw const FormatException('Kindle book exceeds the 128 MB size limit.');
  }
  return compute(_readKindleMetadataFromBytes, bytes);
}

Future<String> _newTemporaryEpubPath(String sourceName) async {
  final temporary = await getTemporaryDirectory();
  final stem = p.basenameWithoutExtension(sourceName);
  final safeStem = stem.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
  return p.join(
    temporary.path,
    'kindle_${safeStem}_${DateTime.now().microsecondsSinceEpoch}.epub',
  );
}

void _convertKindleFile((String sourcePath, String outputPath) args) {
  final bytes = File(args.$1).readAsBytesSync();
  final epub = KindleBook.fromBytes(bytes).toEpub();
  File(args.$2).writeAsBytesSync(epub, flush: true);
}

void _convertKindleBytes((Uint8List bytes, String outputPath) args) {
  final epub = KindleBook.fromBytes(args.$1).toEpub();
  File(args.$2).writeAsBytesSync(epub, flush: true);
}

Map<String, Object?> _readKindleMetadataFromFile(String path) =>
    _readKindleMetadata(File(path).readAsBytesSync());

Map<String, Object?> _readKindleMetadataFromBytes(Uint8List bytes) =>
    _readKindleMetadata(bytes);

Map<String, Object?> _readKindleMetadata(Uint8List bytes) {
  final book = KindleBook.fromBytes(bytes);
  return {'title': book.title, 'coverBytes': book.images.cover?.data};
}

Future<void> _deleteIfPresent(String path) async {
  try {
    await File(path).delete();
  } catch (_) {
    // There may be no output if conversion failed before writing it.
  }
}
