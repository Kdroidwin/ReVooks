import 'dart:io';

import 'package:mekuru/core/platform/android_saf_service.dart';
import 'package:mekuru/features/library/data/services/plain_text_epub.dart';
import 'package:mekuru/features/library/data/services/kindle_book_formats.dart';
import 'package:mekuru/features/library/data/services/saf_book_reference.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Resolves the actual `.epub` file path for reader opening.
class EpubFileResolver {
  Future<String> resolveLocalEpubPath(String storedPath) async {
    final externalReference = ExternalBookReference.decode(storedPath);
    if (externalReference != null) {
      return _resolveExternalBook(externalReference.path);
    }
    final safReference = SafBookReference.decode(storedPath);
    if (safReference != null) return _resolveSafBook(safReference);

    if (p.extension(storedPath).toLowerCase() == '.txt') {
      return _convertTextFileToTemporaryEpub(storedPath);
    }
    if (isKindleBookPath(storedPath)) {
      return convertKindleFileToTemporaryEpub(storedPath);
    }

    final entityType = await FileSystemEntity.type(storedPath);

    if (entityType == FileSystemEntityType.file && _isEpubFile(storedPath)) {
      return storedPath;
    }

    if (entityType == FileSystemEntityType.directory) {
      final directory = Directory(storedPath);

      final fromDirectory = await _findFirstEpubFile(directory);
      if (fromDirectory != null) {
        return fromDirectory;
      }

      final fromParent = await _findFirstEpubFile(directory.parent);
      if (fromParent != null) {
        return fromParent;
      }

      throw FileSystemException('No EPUB file found for directory', storedPath);
    }

    throw FileSystemException(
      'Reader path is not a readable EPUB file',
      storedPath,
    );
  }

  Future<String> _resolveExternalBook(String path) async {
    final extension = p.extension(path).toLowerCase();
    if (extension == '.epub') {
      if (await File(path).exists()) return path;
      throw FileSystemException(
        'The linked EPUB is no longer available.',
        path,
      );
    }
    if (extension == '.txt') return _convertTextFileToTemporaryEpub(path);
    if (isKindleBookPath(path)) {
      if (await File(path).exists()) {
        return convertKindleFileToTemporaryEpub(path);
      }
      throw FileSystemException(
        'The linked Kindle book is no longer available.',
        path,
      );
    }
    throw UnsupportedError('Unsupported linked book type');
  }

  Future<String> _convertTextFileToTemporaryEpub(String sourcePath) async {
    final source = File(sourcePath);
    if (!await source.exists()) {
      throw FileSystemException(
        'The linked TXT file is no longer available.',
        sourcePath,
      );
    }
    final bytes = await source.readAsBytes();
    final name = p.basenameWithoutExtension(sourcePath);
    final temporary = await getTemporaryDirectory();
    final outputPath = p.join(
      temporary.path,
      'linked_book_${DateTime.now().microsecondsSinceEpoch}.epub',
    );
    await File(outputPath).writeAsBytes(
      buildPlainTextEpub(title: name, sourceBytes: bytes),
      flush: true,
    );
    return outputPath;
  }

  Future<String> _resolveSafBook(SafBookReference reference) async {
    final uri = await AndroidSafService.getDocumentUriInTree(
      reference.treeUri,
      reference.relativePath,
    );
    if (uri == null) {
      throw FileSystemException(
        'The linked file is no longer available. Re-add its folder.',
        reference.relativePath,
      );
    }

    final temporary = await getTemporaryDirectory();
    final name = p.basenameWithoutExtension(reference.relativePath);
    final outputPath = p.join(
      temporary.path,
      'linked_book_${DateTime.now().microsecondsSinceEpoch}.epub',
    );
    try {
      final extension = p.extension(reference.relativePath).toLowerCase();
      if (extension == '.txt') {
        final bytes = await AndroidSafService.readBytesFromUri(uri);
        if (bytes == null) {
          throw FileSystemException(
            'Could not read the linked text file.',
            reference.relativePath,
          );
        }
        await File(outputPath).writeAsBytes(
          buildPlainTextEpub(title: name, sourceBytes: bytes),
          flush: true,
        );
      } else if (extension == '.epub') {
        await AndroidSafService.copyUriToFile(uri, outputPath);
      } else if (isKindleBookPath(reference.relativePath)) {
        final size = await AndroidSafService.getDocumentSize(uri);
        if (size != null && size > kindleBookMaxBytes) {
          throw const FormatException(
            'Kindle book exceeds the 128 MB size limit.',
          );
        }
        final bytes = await AndroidSafService.readBytesFromUri(uri);
        if (bytes == null) {
          throw FileSystemException(
            'Could not read the linked Kindle book.',
            reference.relativePath,
          );
        }
        await convertKindleBytesToTemporaryEpub(
          bytes,
          sourceName: reference.relativePath,
          outputPath: outputPath,
        );
      } else {
        throw UnsupportedError('Unsupported linked book type');
      }
      return outputPath;
    } catch (_) {
      try {
        await File(outputPath).delete();
      } catch (_) {
        // The temporary file may not have been created.
      }
      rethrow;
    }
  }

  Future<String?> _findFirstEpubFile(Directory directory) async {
    if (!await directory.exists()) {
      return null;
    }

    final files = <String>[];
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is! File) {
        continue;
      }

      final filePath = entity.path;
      if (_isEpubFile(filePath)) {
        files.add(filePath);
      }
    }

    if (files.isEmpty) {
      return null;
    }

    files.sort();
    return files.first;
  }

  bool _isEpubFile(String filePath) {
    return p.extension(filePath).toLowerCase() == '.epub';
  }
}
