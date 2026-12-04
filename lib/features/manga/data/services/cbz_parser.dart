import 'dart:convert';
import 'dart:isolate' show TransferableTypedData;
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:koni_archive_core/io.dart' as koni_core;
import 'package:koni_sevenz/koni_sevenz.dart' as koni_sevenz;
import 'package:mekuru/core/platform/image_convert.dart';
import 'package:mekuru/features/manga/data/services/comic_info.dart';
import 'package:path/path.dart' as p;
import 'package:rar_reader/rar_reader.dart';

/// Metadata extracted from a CBZ archive.
class CbzMetadata {
  /// Title derived from the CBZ filename (sans extension).
  final String title;

  /// Directory where images were extracted.
  final String imageDirPath;

  /// Sorted list of image filenames (basename only).
  final List<String> imageFileNames;

  /// Path to the cover image (first image by natural sort).
  final String? coverImagePath;

  /// Page dimensions keyed by the extracted filename, read from image headers
  /// during extraction. Pages whose header could not be parsed are absent.
  final Map<String, ImageDimensions> imageDimensions;

  /// Path to an embedded `.mokuro` OCR manifest extracted from the archive,
  /// or null when the archive carries none.
  final String? mokuroJsonPath;

  /// Each extracted filename's path inside the archive (`ch2/001.jpg` for a
  /// page saved as `ch2_001.jpg`), with '/' between folders.
  final Map<String, String> archivePaths;

  /// The archive's ComicInfo.xml; null when it has none or it is unreadable.
  final ComicInfo? comicInfo;

  const CbzMetadata({
    required this.title,
    required this.imageDirPath,
    required this.imageFileNames,
    this.coverImagePath,
    this.imageDimensions = const {},
    this.mokuroJsonPath,
    this.archivePaths = const {},
    this.comicInfo,
  });

  /// Dimensions for [imageFileName], or null if its header was unreadable.
  ImageDimensions? dimensionsOf(String imageFileName) =>
      imageDimensions[imageFileName];
}

/// Image dimensions read from file headers without full decode.
class ImageDimensions {
  final int width;
  final int height;
  const ImageDimensions(this.width, this.height);
}

/// Reads an image's pixel dimensions straight out of its header bytes.
///
/// JPEG and PNG — effectively every page in a manga archive — are parsed
/// directly, because `image`'s own `startDecode` is not a header read for
/// JPEG: it walks the frame and allocates the full coefficient buffer, which
/// measures ~31ms on a single 1600x2300 page and scales with pixel count, not
/// file size. A direct SOF read is ~2µs. AVIF, which the package cannot
/// read, is parsed directly too. Other formats fall back to the package
/// decoder, which is correct and rare enough not to matter.
///
/// Returns null for bytes that carry no readable header rather than throwing.
ImageDimensions? readImageDimensionsFromBytes(Uint8List bytes) {
  try {
    return _jpegDimensions(bytes) ??
        _pngDimensions(bytes) ??
        _avifDimensions(bytes) ??
        _fallbackDimensions(bytes);
  } catch (e) {
    debugPrint('[CbzParser] Failed to read image dimensions: $e');
    return null;
  }
}

/// Dimensions for thumbnail safety checks using only compact image headers.
/// Returns null for formats without a bounded parser rather than decoding the
/// full image just to determine its size.
ImageDimensions? readSafeImageDimensionsFromBytes(Uint8List bytes) {
  try {
    return _jpegDimensions(bytes) ??
        _pngDimensions(bytes) ??
        _avifDimensions(bytes) ??
        _gifDimensions(bytes) ??
        _webpDimensions(bytes) ??
        _bmpDimensions(bytes) ??
        _tiffDimensions(bytes);
  } catch (_) {
    return null;
  }
}

ImageDimensions? _gifDimensions(Uint8List bytes) {
  if (bytes.length < 10 ||
      (String.fromCharCodes(bytes, 0, 6) != 'GIF87a' &&
          String.fromCharCodes(bytes, 0, 6) != 'GIF89a')) {
    return null;
  }
  final width = bytes[6] | (bytes[7] << 8);
  final height = bytes[8] | (bytes[9] << 8);
  return width > 0 && height > 0 ? ImageDimensions(width, height) : null;
}

ImageDimensions? _webpDimensions(Uint8List bytes) {
  if (bytes.length < 30 ||
      String.fromCharCodes(bytes, 0, 4) != 'RIFF' ||
      String.fromCharCodes(bytes, 8, 12) != 'WEBP') {
    return null;
  }
  final chunk = String.fromCharCodes(bytes, 12, 16);
  if (chunk == 'VP8X') {
    final width = 1 + bytes[24] + (bytes[25] << 8) + (bytes[26] << 16);
    final height = 1 + bytes[27] + (bytes[28] << 8) + (bytes[29] << 16);
    return ImageDimensions(width, height);
  }
  if (chunk == 'VP8 ' &&
      bytes[23] == 0x9D &&
      bytes[24] == 0x01 &&
      bytes[25] == 0x2A) {
    final width = ((bytes[26] | (bytes[27] << 8)) & 0x3FFF);
    final height = ((bytes[28] | (bytes[29] << 8)) & 0x3FFF);
    return width > 0 && height > 0 ? ImageDimensions(width, height) : null;
  }
  if (chunk == 'VP8L' && bytes[20] == 0x2F) {
    final width = 1 + bytes[21] + ((bytes[22] & 0x3F) << 8);
    final height =
        1 +
        ((bytes[22] & 0xC0) >> 6) +
        (bytes[23] << 2) +
        ((bytes[24] & 0x0F) << 10);
    return ImageDimensions(width, height);
  }
  return null;
}

ImageDimensions? _bmpDimensions(Uint8List bytes) {
  if (bytes.length < 26 || bytes[0] != 0x42 || bytes[1] != 0x4D) {
    return null;
  }
  int readInt32(int offset) =>
      bytes[offset] |
      (bytes[offset + 1] << 8) |
      (bytes[offset + 2] << 16) |
      (bytes[offset + 3] << 24);
  final width = readInt32(18).abs();
  final height = readInt32(22).abs();
  return width > 0 && height > 0 ? ImageDimensions(width, height) : null;
}

ImageDimensions? _tiffDimensions(Uint8List bytes) {
  if (bytes.length < 8) return null;
  final littleEndian = bytes[0] == 0x49 && bytes[1] == 0x49;
  final bigEndian = bytes[0] == 0x4d && bytes[1] == 0x4d;
  if (!littleEndian && !bigEndian) return null;

  int read16(int offset) {
    if (offset < 0 || offset + 2 > bytes.length) {
      throw const FormatException('Truncated TIFF header.');
    }
    return littleEndian
        ? bytes[offset] | (bytes[offset + 1] << 8)
        : (bytes[offset] << 8) | bytes[offset + 1];
  }

  int read32(int offset) {
    if (offset < 0 || offset + 4 > bytes.length) {
      throw const FormatException('Truncated TIFF header.');
    }
    return littleEndian
        ? bytes[offset] |
              (bytes[offset + 1] << 8) |
              (bytes[offset + 2] << 16) |
              (bytes[offset + 3] << 24)
        : (bytes[offset] << 24) |
              (bytes[offset + 1] << 16) |
              (bytes[offset + 2] << 8) |
              bytes[offset + 3];
  }

  try {
    // Classic TIFF uses magic 42 and a 32-bit offset to its first IFD.
    if (read16(2) != 42) return null;
    final ifdOffset = read32(4);
    if (ifdOffset < 8 || ifdOffset + 2 > bytes.length) return null;
    final entryCount = read16(ifdOffset);
    if (entryCount > 4096 || ifdOffset + 2 + entryCount * 12 > bytes.length) {
      return null;
    }

    int? width;
    int? height;
    for (var index = 0; index < entryCount; index++) {
      final offset = ifdOffset + 2 + index * 12;
      final tag = read16(offset);
      if (tag != 256 && tag != 257) continue;
      final type = read16(offset + 2);
      final count = read32(offset + 4);
      if (count != 1) continue;
      final value = switch (type) {
        3 => read16(offset + 8),
        4 => read32(offset + 8),
        _ => 0,
      };
      if (tag == 256) {
        width = value;
      } else {
        height = value;
      }
    }
    if (width == null || height == null || width <= 0 || height <= 0) {
      return null;
    }
    return ImageDimensions(width, height);
  } catch (_) {
    return null;
  }
}

/// JPEG: walk the marker segments to the frame header (SOF0-SOF15, excluding
/// the DHT/JPG/DAC markers that share the range) and read its size fields.
ImageDimensions? _jpegDimensions(Uint8List b) {
  if (b.length < 4 || b[0] != 0xFF || b[1] != 0xD8) return null;
  var i = 2;
  while (i + 9 < b.length) {
    if (b[i] != 0xFF) {
      i++;
      continue;
    }
    final marker = b[i + 1];
    // Padding and standalone markers carry no length field.
    if (marker == 0xFF ||
        marker == 0x01 ||
        (marker >= 0xD0 && marker <= 0xD8)) {
      i += marker == 0xFF ? 1 : 2;
      continue;
    }
    if (marker == 0xDA) return null; // start of scan: no frame header found
    final isFrameHeader =
        marker >= 0xC0 &&
        marker <= 0xCF &&
        marker != 0xC4 &&
        marker != 0xC8 &&
        marker != 0xCC;
    if (isFrameHeader) {
      final height = (b[i + 5] << 8) | b[i + 6];
      final width = (b[i + 7] << 8) | b[i + 8];
      return width > 0 && height > 0 ? ImageDimensions(width, height) : null;
    }
    final segmentLength = (b[i + 2] << 8) | b[i + 3];
    if (segmentLength < 2) return null; // malformed; refuse to loop forever
    i += 2 + segmentLength;
  }
  return null;
}

/// PNG: the IHDR chunk is fixed at offset 16, immediately after the 8-byte
/// signature and the chunk's own length/type fields.
ImageDimensions? _pngDimensions(Uint8List b) {
  const signature = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
  if (b.length < 24) return null;
  for (var i = 0; i < signature.length; i++) {
    if (b[i] != signature[i]) return null;
  }
  final width = (b[16] << 24) | (b[17] << 16) | (b[18] << 8) | b[19];
  final height = (b[20] << 24) | (b[21] << 16) | (b[22] << 8) | b[23];
  return width > 0 && height > 0 ? ImageDimensions(width, height) : null;
}

/// AVIF: the largest `ispe` (image spatial extent) property under
/// meta/iprp/ipco. The primary image's is the largest: a grid's covers its
/// tiles, an alpha plane matches it, a thumbnail is smaller.
// ponytail: ignores `irot`, so a rotated AVIF reports its stored size, which
// is also what the OCR decoders (ImageIO, libavif, BitmapRegionDecoder) read.
ImageDimensions? _avifDimensions(Uint8List b) {
  if (!isAvif(b)) return null;
  int u32(int i) =>
      (b[i] << 24) | (b[i + 1] << 16) | (b[i + 2] << 8) | b[i + 3];
  ImageDimensions? best;
  var bestArea = 0;
  void walk(int start, int end) {
    for (var i = start; i + 8 <= end;) {
      final size = u32(i);
      // 0 (to end of file) and 1 (64-bit size) only appear on mdat, which
      // follows meta.
      if (size < 8) return;
      final boxEnd = i + size < end ? i + size : end;
      switch (String.fromCharCodes(b, i + 4, i + 8)) {
        case 'meta':
          walk(i + 12, boxEnd); // a full box: version and flags come first
        case 'iprp' || 'ipco':
          walk(i + 8, boxEnd);
        case 'ispe' when i + 20 <= boxEnd:
          final width = u32(i + 12);
          final height = u32(i + 16);
          if (width * height > bestArea) {
            bestArea = width * height;
            best = ImageDimensions(width, height);
          }
      }
      i += size;
    }
  }

  walk(0, b.length);
  return best;
}

/// Reads image dimensions from the first 64 KB of the file at [path] —
/// enough for the JPEG SOF, PNG IHDR and AVIF meta headers above without
/// pulling whole pages into memory.
Future<ImageDimensions?> readImageDimensionsFromFile(String path) async {
  final raf = await File(path).open();
  try {
    return readImageDimensionsFromBytes(await raf.read(65536));
  } finally {
    await raf.close();
  }
}

ImageDimensions? _fallbackDimensions(Uint8List bytes) {
  final info = img.findDecoderForData(bytes)?.startDecode(bytes);
  if (info == null || info.width <= 0 || info.height <= 0) return null;
  return ImageDimensions(info.width, info.height);
}

/// Handles one file entry of an archive; [read] returns its data.
typedef _OnFile =
    Future<void> Function(String entryPath, Uint8List Function() read);

enum _ComicArchiveKind { zip, rar, lha, sevenZip }

class _SevenZipArchive {
  const _SevenZipArchive(this.reader, this.source);

  final koni_core.ArchiveReader reader;
  final koni_core.FileByteSource source;

  Future<void> close() async {
    try {
      await reader.close();
    } finally {
      await source.close();
    }
  }
}

/// Parses manga archives into sorted image collections: ZIP/CBZ, RAR/CBR,
/// 7z/CB7, and LHA/LZH.
///
/// The archives hold image files (.jpg, .png, etc). This parser extracts the
/// images, sorts them naturally by filename, and provides metadata
/// compatible with the manga reader.
Future<TransferableTypedData?> _readArchiveImageBytesInIsolate(
  (String, String, int) args,
) async {
  final bytes = await CbzParser.readImageEntryBytes(
    args.$1,
    args.$2,
    maxBytes: args.$3,
  );
  return bytes == null ? null : TransferableTypedData.fromList([bytes]);
}

class CbzParser {
  static const Set<String> imageExtensions = {
    '.jpg',
    '.jpeg',
    '.png',
    '.gif',
    '.webp',
    '.bmp',
    '.tiff',
    '.tif',
    '.avif',
  };

  /// Canonical file name for page [oneBasedIndex] in a converted or exported
  /// manga book: zero-padded index plus [sourceName]'s lowercased extension,
  /// so natural and lexicographic sorts agree on the page order.
  // ponytail: pads to 4 digits — a >9999-page volume would sort wrong.
  static String pageFileName(int oneBasedIndex, String sourceName) =>
      '${oneBasedIndex.toString().padLeft(4, '0')}'
      '${p.extension(sourceName).toLowerCase()}';

  /// File name an embedded `.mokuro` manifest is extracted to (in the book
  /// dir, beside `images/`).
  static const String embeddedMokuroFileName = 'embedded.mokuro';

  /// Extract a ZIP or RAR archive to [outputDir] and return metadata.
  ///
  /// Images are extracted to `[outputDir]/images/`. Files nested in
  /// subdirectories within the archive are flattened into the images folder.
  /// Non-image files (e.g., metadata XML, thumbs.db) are skipped. A RAR
  /// archive throws [RarException] (a [FormatException]) when it can't be
  /// read, including the [RarEncryptedException] and
  /// [RarSolidUnsupportedException] cases.
  static Future<CbzMetadata> extract(
    String cbzPath,
    String outputDir, {
    void Function(double progress)? onProgress,
  }) async {
    final title = p.basenameWithoutExtension(cbzPath);
    final imageDir = Directory(p.join(outputDir, 'images'));
    await imageDir.create(recursive: true);

    final imageDimensions = <String, ImageDimensions>{};
    // Saved page name → its path in the archive, which decides page order.
    final entryPaths = <String, String>{};
    String? mokuroJsonPath;
    ComicInfo? comicInfo;

    Future<void> writeImage(String entryPath, Uint8List data) async {
      final fileName = p.basename(entryPath);

      // Handle duplicate filenames from nested dirs by prefixing
      var outputName = fileName;
      if (entryPaths.containsKey(outputName)) {
        final parentDir = p.basename(p.dirname(entryPath));
        final stem = p.basenameWithoutExtension(fileName);
        final ext = p.extension(fileName);
        final prefix = (parentDir.isNotEmpty && parentDir != '.')
            ? '${parentDir}_'
            : '';
        final baseName = '$prefix$stem';
        outputName = '$baseName$ext';

        var suffix = 2;
        while (entryPaths.containsKey(outputName)) {
          outputName = '${baseName}_$suffix$ext';
          suffix++;
        }
      }

      await File(p.join(imageDir.path, outputName)).writeAsBytes(data);
      entryPaths[outputName] = entryPath;

      // The decompressed bytes are already in hand, so take the page size
      // now rather than reading every page back off disk after extraction.
      final dimensions = readImageDimensionsFromBytes(data);
      if (dimensions != null) {
        imageDimensions[outputName] = dimensions;
      }
    }

    // Every file entry of either archive type, in archive order. [read]
    // decompresses it; only pages and the manifest are read.
    Future<void> onFile(String entryPath, Uint8List Function() read) async {
      final baseName = p.basename(entryPath);
      if (baseName.startsWith('.')) return;
      if (isImageFile(baseName)) {
        await writeImage(entryPath, read());
      } else if (mokuroJsonPath == null &&
          p.extension(baseName).toLowerCase() == '.mokuro') {
        // An embedded mokuro OCR manifest (images + .mokuro archived
        // together) travels with the archive; extract it beside images/ so
        // the importer can restore tap-to-lookup without re-running OCR.
        final outPath = p.join(outputDir, embeddedMokuroFileName);
        await File(outPath).writeAsBytes(read());
        mokuroJsonPath = outPath;
      } else if (comicInfo == null &&
          baseName.toLowerCase() == 'comicinfo.xml') {
        comicInfo = ComicInfo.tryParse(
          utf8.decode(read(), allowMalformed: true),
        );
      }
    }

    // Prefer content signatures, with extensions as a fallback for LHA and
    // 7z variants. A .cbr may still contain ZIP data and a .cbz may contain
    // RAR data, so preserve signature-based detection for those formats.
    switch (await _archiveKind(cbzPath)) {
      case _ComicArchiveKind.rar:
        await _extractNative(
          cbzPath,
          onFile,
          onProgress,
          format: RarReaderFormat.rar,
        );
        break;
      case _ComicArchiveKind.lha:
        await _extractNative(
          cbzPath,
          onFile,
          onProgress,
          format: RarReaderFormat.lha,
        );
        break;
      case _ComicArchiveKind.sevenZip:
        await _extractSevenZip(cbzPath, onFile, onProgress);
        break;
      case _ComicArchiveKind.zip:
        await _extractZip(cbzPath, onFile, onProgress);
        break;
    }

    // Pages in natural order of their full path in the archive, ignoring
    // case (as Komga and Mihon read CBZs): ch1/10.jpg comes before ch2/1.jpg
    // whatever the flattened names or the archive's entry order.
    final imageFileNames = entryPaths.keys.toList()
      ..sort(
        (a, b) => _naturalCompare(
          entryPaths[a]!.toLowerCase(),
          entryPaths[b]!.toLowerCase(),
        ),
      );

    // Cover is the first image
    final coverImagePath = imageFileNames.isNotEmpty
        ? p.join(imageDir.path, imageFileNames.first)
        : null;

    debugPrint(
      '[CbzParser] Extracted ${imageFileNames.length} images from "$title"',
    );

    return CbzMetadata(
      title: title,
      imageDirPath: imageDir.path,
      imageFileNames: imageFileNames,
      coverImagePath: coverImagePath,
      imageDimensions: imageDimensions,
      mokuroJsonPath: mokuroJsonPath,
      archivePaths: entryPaths,
      comicInfo: comicInfo,
    );
  }

  /// Copy the page images in [sourceDirPath] into a book-owned directory.
  /// This follows the same page ordering and flattening rules as [extract],
  /// so an image folder becomes one manga book in the library.
  static Future<CbzMetadata> extractFolder(
    String sourceDirPath,
    String outputDir, {
    void Function(double progress)? onProgress,
  }) async {
    final sourceDir = Directory(sourceDirPath);
    if (!await sourceDir.exists()) {
      throw FileSystemException('Image folder does not exist', sourceDirPath);
    }

    final files = <File>[];
    await for (final entity in sourceDir.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (name.startsWith('.')) continue;
      if (isImageFile(name) || p.extension(name).toLowerCase() == '.mokuro') {
        files.add(entity);
      }
    }
    files.sort((a, b) {
      final aRelative = p
          .relative(a.path, from: sourceDirPath)
          .replaceAll('\\', '/');
      final bRelative = p
          .relative(b.path, from: sourceDirPath)
          .replaceAll('\\', '/');
      return _naturalCompare(aRelative.toLowerCase(), bRelative.toLowerCase());
    });

    final imageDir = Directory(p.join(outputDir, 'images'));
    await imageDir.create(recursive: true);
    final imageDimensions = <String, ImageDimensions>{};
    final entryPaths = <String, String>{};
    String? mokuroJsonPath;
    final imageFiles = files.where((file) => isImageFile(file.path)).toList();
    final mokuroFiles = files
        .where((file) => p.extension(file.path).toLowerCase() == '.mokuro')
        .toList();
    final total = imageFiles.length + (mokuroFiles.isEmpty ? 0 : 1);
    var done = 0;

    for (final file in imageFiles) {
      final relativePath = p
          .relative(file.path, from: sourceDirPath)
          .replaceAll('\\', '/');
      final bytes = await file.readAsBytes();
      final fileName = p.basename(relativePath);
      var outputName = fileName;
      if (entryPaths.containsKey(outputName)) {
        final parentDir = p.basename(p.posix.dirname(relativePath));
        final stem = p.basenameWithoutExtension(fileName);
        final ext = p.extension(fileName);
        final baseName = parentDir.isNotEmpty && parentDir != '.'
            ? '${parentDir}_$stem'
            : stem;
        outputName = '$baseName$ext';
        var suffix = 2;
        while (entryPaths.containsKey(outputName)) {
          outputName = '${baseName}_$suffix$ext';
          suffix++;
        }
      }

      await File(p.join(imageDir.path, outputName)).writeAsBytes(bytes);
      entryPaths[outputName] = relativePath;
      final dimensions = readImageDimensionsFromBytes(bytes);
      if (dimensions != null) imageDimensions[outputName] = dimensions;
      onProgress?.call(++done / (total == 0 ? 1 : total));
    }

    if (mokuroFiles.isNotEmpty) {
      mokuroJsonPath = p.join(outputDir, embeddedMokuroFileName);
      await mokuroFiles.first.copy(mokuroJsonPath);
      onProgress?.call(++done / total);
    }

    final imageFileNames = entryPaths.keys.toList()
      ..sort(
        (a, b) => _naturalCompare(
          entryPaths[a]!.toLowerCase(),
          entryPaths[b]!.toLowerCase(),
        ),
      );
    final coverImagePath = imageFileNames.isEmpty
        ? null
        : p.join(imageDir.path, imageFileNames.first);
    final title = p.basename(p.normalize(sourceDirPath));

    return CbzMetadata(
      title: title.isEmpty ? 'Manga' : title,
      imageDirPath: imageDir.path,
      imageFileNames: imageFileNames,
      coverImagePath: coverImagePath,
      imageDimensions: imageDimensions,
      mokuroJsonPath: mokuroJsonPath,
      archivePaths: entryPaths,
    );
  }

  /// Lists image entry paths without writing extracted pages to the library.
  /// SAF-linked archives keep only this small index and stage images in the
  /// temporary cache while the reader is open.
  static Future<List<String>> listImageEntryPaths(
    String archivePath, {
    void Function(double progress)? onProgress,
  }) async {
    final result = <String>[];
    final kind = await _archiveKind(archivePath);
    if (kind == _ComicArchiveKind.rar || kind == _ComicArchiveKind.lha) {
      final length = await File(archivePath).length();
      final reader = RarReader.open(
        archivePath,
        format: kind == _ComicArchiveKind.lha
            ? RarReaderFormat.lha
            : RarReaderFormat.rar,
      );
      try {
        for (
          var entry = reader.nextEntry();
          entry != null;
          entry = reader.nextEntry()
        ) {
          if (entry.isFile &&
              !p.posix.basename(entry.name).startsWith('.') &&
              isImageFile(entry.name)) {
            result.add(entry.name.replaceAll('\\', '/'));
          }
          onProgress?.call(
            length == 0 ? 1 : (reader.bytesConsumed / length).clamp(0, 1),
          );
        }
      } finally {
        reader.close();
      }
    } else if (kind == _ComicArchiveKind.sevenZip) {
      final archive = await _openSevenZipArchive(archivePath);
      try {
        final files = archive.reader.entries
            .where((entry) => entry.isFile)
            .toList(growable: false);
        var done = 0;
        for (final entry in files) {
          if (!p.posix.basename(entry.path).startsWith('.') &&
              isImageFile(entry.path)) {
            result.add(entry.path);
          }
          onProgress?.call(files.isEmpty ? 1 : ++done / files.length);
        }
      } finally {
        await archive.close();
      }
    } else {
      final input = InputFileStream(archivePath);
      try {
        final files = ZipDecoder().decodeStream(input).where((f) => f.isFile);
        final total = files.length;
        var done = 0;
        for (final file in files) {
          if (!p.posix.basename(file.name).startsWith('.') &&
              isImageFile(file.name)) {
            result.add(file.name.replaceAll('\\', '/'));
          }
          file.clear();
          onProgress?.call(total == 0 ? 1 : ++done / total);
        }
      } finally {
        await input.close();
      }
    }
    result.sort((a, b) => _naturalCompare(a.toLowerCase(), b.toLowerCase()));
    return result;
  }

  /// Reads one image entry for a linked archive's cached library cover.
  /// The remaining pages continue to come from the source archive while the
  /// reader is open.
  static Future<Uint8List?> readImageEntryBytes(
    String archivePath,
    String entryPath, {
    int maxBytes = 16 * 1024 * 1024,
  }) async {
    final normalizedTarget = entryPath.replaceAll('\\', '/');
    final kind = await _archiveKind(archivePath);
    if (kind == _ComicArchiveKind.rar || kind == _ComicArchiveKind.lha) {
      final reader = RarReader.open(
        archivePath,
        format: kind == _ComicArchiveKind.lha
            ? RarReaderFormat.lha
            : RarReaderFormat.rar,
      );
      try {
        for (
          var entry = reader.nextEntry();
          entry != null;
          entry = reader.nextEntry()
        ) {
          if (!entry.isFile ||
              entry.name.replaceAll('\\', '/') != normalizedTarget) {
            continue;
          }
          final entrySize = reader.currentEntrySize;
          if (entrySize != null && entrySize > maxBytes) return null;
          final bytes = reader.readEntry();
          if (bytes.length > maxBytes) return null;
          return Uint8List.fromList(bytes);
        }
        return null;
      } finally {
        reader.close();
      }
    }

    if (kind == _ComicArchiveKind.sevenZip) {
      final archive = await _openSevenZipArchive(archivePath);
      try {
        koni_core.ArchiveEntry? entry;
        for (final candidate in archive.reader.entries) {
          if (candidate.path == normalizedTarget && candidate.isFile) {
            entry = candidate;
            break;
          }
        }
        if (entry == null || entry.uncompressedSize > maxBytes) {
          return null;
        }
        return await _readSevenZipEntry(archive.reader, entry, maxBytes);
      } finally {
        await archive.close();
      }
    }

    final input = InputFileStream(archivePath);
    try {
      final entry = ZipDecoder().decodeStream(input).findFile(normalizedTarget);
      if (entry == null || !entry.isFile || entry.size > maxBytes) {
        return null;
      }
      final bytes = Uint8List.fromList(entry.content as List<int>);
      entry.clear();
      return bytes;
    } finally {
      await input.close();
    }
  }

  /// Extracts one page away from the UI isolate. Linked archives are read
  /// directly from their original file; only the requested page bytes cross
  /// back to the reader, without making an archive or page copy on disk.
  static Future<Uint8List?> readImageEntryBytesInBackground(
    String archivePath,
    String entryPath, {
    int maxBytes = 16 * 1024 * 1024,
  }) async {
    final transferable = await compute(_readArchiveImageBytesInIsolate, (
      archivePath,
      entryPath,
      maxBytes,
    ), debugLabel: 'read linked comic page');
    return transferable?.materialize().asUint8List();
  }

  /// Reads the first cover candidate. ZIP archives are inspected once and
  /// only the selected image is decompressed; other formats use their
  /// existing random/stream readers with the same size cap.
  static Future<Uint8List?> readCoverImageBytes(
    String archivePath, {
    int maxBytes = 16 * 1024 * 1024,
  }) async {
    final kind = await _archiveKind(archivePath);
    if (kind == _ComicArchiveKind.zip) {
      final input = InputFileStream(archivePath);
      try {
        final archive = ZipDecoder().decodeStream(input);
        final candidates =
            archive
                .where((entry) => entry.isFile && isImageFile(entry.name))
                .toList()
              ..sort((a, b) => a.name.compareTo(b.name));
        for (final entry in candidates) {
          if (entry.size > maxBytes) continue;
          final bytes = entry.content;
          if (bytes.length <= maxBytes) return Uint8List.fromList(bytes);
        }
        return null;
      } finally {
        await input.close();
      }
    }
    final paths = await listImageEntryPaths(archivePath);
    final first = coverCandidates(paths).firstOrNull;
    return first == null
        ? null
        : readImageEntryBytes(archivePath, first, maxBytes: maxBytes);
  }

  static Future<_ComicArchiveKind> _archiveKind(String path) async {
    final file = await File(path).open();
    try {
      final head = await file.read(16);
      if (RarReader.isRar(head)) return _ComicArchiveKind.rar;
      if (_startsWith(head, const [0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c])) {
        return _ComicArchiveKind.sevenZip;
      }
      if (_startsWith(head, const [0x50, 0x4b, 0x03, 0x04]) ||
          _startsWith(head, const [0x50, 0x4b, 0x05, 0x06]) ||
          _startsWith(head, const [0x50, 0x4b, 0x07, 0x08])) {
        return _ComicArchiveKind.zip;
      }
      final extension = p.extension(path).toLowerCase();
      if (_looksLikeLha(head) || extension == '.lzh' || extension == '.lha') {
        return _ComicArchiveKind.lha;
      }
      if (extension == '.7z' || extension == '.cb7') {
        return _ComicArchiveKind.sevenZip;
      }
      return _ComicArchiveKind.zip;
    } finally {
      await file.close();
    }
  }

  static Future<_SevenZipArchive> _openSevenZipArchive(String path) async {
    final source = await koni_core.FileByteSource.open(path);
    try {
      final reader =
          await koni_core.ArchiveFormatRegistry([
            const koni_sevenz.SevenZFormat(),
          ]).openReader(
            source,
            options: const koni_core.ArchiveReadOptions(
              maxEntryCount: 200000,
              maxEntrySize: 256 * 1024 * 1024,
            ),
          );
      return _SevenZipArchive(reader, source);
    } catch (_) {
      await source.close();
      rethrow;
    }
  }

  static Future<Uint8List> _readSevenZipEntry(
    koni_core.ArchiveReader reader,
    koni_core.ArchiveEntry entry,
    int maxBytes,
  ) async {
    final bytes = BytesBuilder(copy: false);
    var total = 0;
    await for (final chunk in reader.openRead(entry)) {
      total += chunk.length;
      if (total > maxBytes) {
        throw FormatException(
          'SevenZip entry exceeds the $maxBytes byte read limit',
          entry.path,
        );
      }
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }

  static bool _startsWith(List<int> bytes, List<int> signature) =>
      bytes.length >= signature.length &&
      List.generate(
        signature.length,
        (index) => bytes[index] == signature[index],
      ).every((matches) => matches);

  static bool _looksLikeLha(List<int> head) {
    if (head.length < 7) return false;
    final method = String.fromCharCodes(head.sublist(2, 7));
    return method.startsWith('-lh') ||
        method.startsWith('-lz') ||
        method.startsWith('-pm');
  }

  static Future<void> _extractZip(
    String path,
    _OnFile onFile,
    void Function(double progress)? onProgress,
  ) async {
    // Stream-decode from disk: entries stay file-backed windows instead of
    // one whole-archive Uint8List.
    final input = InputFileStream(path);
    try {
      final files = ZipDecoder().decodeStream(input).where((f) => f.isFile);
      final total = files.length;
      var done = 0;
      for (final file in files) {
        await onFile(file.name, () => file.content);
        // clear(), never close(): every entry shares the one file handle
        // owned by `input` — closing an entry would truncate all later ones.
        file.clear();
        onProgress?.call(++done / total);
      }
    } finally {
      // Awaited: an unawaited close races file deletion on Windows
      // (sharing violation) — same reason as kanjivg_download_service.
      await input.close();
    }
  }

  /// One pass in archive order: a solid RAR decompresses as one stream, so
  /// entries can't be revisited or counted up front.
  static Future<void> _extractNative(
    String path,
    _OnFile onFile,
    void Function(double progress)? onProgress, {
    required RarReaderFormat format,
  }) async {
    final length = await File(path).length();
    final reader = RarReader.open(path, format: format);
    try {
      for (var e = reader.nextEntry(); e != null; e = reader.nextEntry()) {
        if (e.isFile) await onFile(e.name, reader.readEntry);
        onProgress?.call(reader.bytesConsumed / length);
      }
      onProgress?.call(1.0);
    } finally {
      reader.close();
    }
  }

  static Future<void> _extractSevenZip(
    String path,
    _OnFile onFile,
    void Function(double progress)? onProgress,
  ) async {
    final archive = await _openSevenZipArchive(path);
    try {
      final files = archive.reader.entries
          .where((entry) => entry.isFile)
          .toList(growable: false);
      var done = 0;
      for (final entry in files) {
        final baseName = p.posix.basename(entry.path);
        final isMetadata =
            p.extension(baseName).toLowerCase() == '.mokuro' ||
            baseName.toLowerCase() == 'comicinfo.xml';
        if (baseName.startsWith('.') ||
            (!isImageFile(baseName) && !isMetadata)) {
          onProgress?.call(files.isEmpty ? 1 : ++done / files.length);
          continue;
        }
        if (entry.isEncrypted) {
          throw FormatException('Encrypted archive entry: ${entry.path}');
        }
        final bytes = await _readSevenZipEntry(
          archive.reader,
          entry,
          256 * 1024 * 1024,
        );
        await onFile(entry.path, () => bytes);
        onProgress?.call(files.isEmpty ? 1 : ++done / files.length);
      }
      onProgress?.call(1);
    } finally {
      await archive.close();
    }
  }

  // ── Private helpers ──

  /// True for file names with one of [imageExtensions].
  static bool isImageFile(String fileName) =>
      imageExtensions.contains(p.extension(fileName).toLowerCase());

  /// Image file names in cover order: a plain ASCII sort, not the natural
  /// order pages are read in. The mokuro page order does not always start
  /// with the cover (names like `_01.jpg` or `000.jpg` precede numbered
  /// pages, and the ASCII sort puts them first). The manga import and the
  /// full restore both take the first existing name from this list.
  static List<String> coverCandidates(Iterable<String> fileNames) =>
      fileNames.where(isImageFile).toList()..sort();

  /// Natural string comparison that handles embedded numbers.
  /// Matches the algorithm in MokuroParser for consistency.
  static int compareNaturalPaths(String a, String b) =>
      _naturalCompare(a.toLowerCase(), b.toLowerCase());

  static int _naturalCompare(String a, String b) {
    final aSegments = _splitNumeric(a);
    final bSegments = _splitNumeric(b);
    final len = aSegments.length < bSegments.length
        ? aSegments.length
        : bSegments.length;

    for (var i = 0; i < len; i++) {
      final aNum = int.tryParse(aSegments[i]);
      final bNum = int.tryParse(bSegments[i]);
      if (aNum != null && bNum != null) {
        if (aNum != bNum) return aNum.compareTo(bNum);
      } else {
        final cmp = aSegments[i].compareTo(bSegments[i]);
        if (cmp != 0) return cmp;
      }
    }
    return aSegments.length.compareTo(bSegments.length);
  }

  static List<String> _splitNumeric(String s) {
    return RegExp(r'(\d+|\D+)').allMatches(s).map((m) => m.group(0)!).toList();
  }
}
