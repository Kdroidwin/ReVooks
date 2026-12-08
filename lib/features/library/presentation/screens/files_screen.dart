import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:image/image.dart' as img;
import 'package:mekuru/core/platform/android_saf_service.dart';
import 'package:mekuru/core/database/database_provider.dart' show Book;
import 'package:mekuru/features/library/data/services/file_browser_cache.dart';
import 'package:mekuru/features/library/data/services/audio_book_formats.dart';
import 'package:mekuru/features/library/data/services/epub_parser.dart';
import 'package:mekuru/features/library/data/services/kindle_book_formats.dart';
import 'package:mekuru/features/library/presentation/providers/library_providers.dart';
import 'package:mekuru/features/settings/presentation/providers/app_settings_providers.dart';
import 'package:mekuru/features/manga/data/services/cbz_parser.dart';
import 'package:mekuru/features/manga/data/services/pdf_pages.dart';
import 'package:mekuru/l10n/l10n.dart';
import 'package:mekuru/shared/utils/app_routes.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

const _fileBrowserBookExtensions = {
  '.epub',
  '.txt',
  '.pdf',
  ...kindleBookExtensions,
  ...audioBookExtensions,
};
const _fileBrowserArchiveExtensions = {
  '.zip',
  '.cbz',
  '.rar',
  '.cbr',
  '.7z',
  '.cb7',
  '.lzh',
  '.lha',
};
const _maxFileBrowserEntries = 5000;

enum _FilesFilter { all, folders, books, archives, images, audio }

bool _isCoverSourceFile(String path) {
  final extension = p.extension(path).toLowerCase();
  return CbzParser.isImageFile(path) ||
      _fileBrowserArchiveExtensions.contains(extension) ||
      const {'.epub', '.pdf'}.contains(extension) ||
      kindleBookExtensions.contains(extension);
}

Future<Map<String, Object?>> _scanFileBrowserDirectory(String path) async {
  final directories = <Map<String, Object>>[];
  final files = <Map<String, Object>>[];
  var truncated = false;
  await for (final entity in Directory(path).list(followLinks: false)) {
    final name = p.basename(entity.path);
    if (name.startsWith('.')) continue;
    final isDirectory = entity is Directory;
    final isFile = entity is File;
    if (!isDirectory && !isFile) continue;
    if (isFile) {
      final extension = p.extension(name).toLowerCase();
      if (!_fileBrowserBookExtensions.contains(extension) &&
          !_fileBrowserArchiveExtensions.contains(extension) &&
          !CbzParser.isImageFile(name)) {
        continue;
      }
    }
    FileStat stat;
    try {
      stat = await entity.stat();
    } catch (_) {
      continue;
    }
    final metadata = <String, Object>{
      'path': entity.path,
      'isDirectory': isDirectory,
      'length': isFile ? stat.size : 0,
      'modifiedMs': stat.modified.millisecondsSinceEpoch,
    };
    if (entity is Directory) {
      directories.add(metadata);
    } else {
      files.add(metadata);
    }
    if (directories.length + files.length > _maxFileBrowserEntries) {
      truncated = true;
      break;
    }
  }
  int compareEntries(Map<String, Object> a, Map<String, Object> b) => p
      .basename(a['path']! as String)
      .toLowerCase()
      .compareTo(p.basename(b['path']! as String).toLowerCase());

  directories.sort(compareEntries);
  files.sort(compareEntries);
  final entries = [
    ...directories,
    ...files,
  ].take(_maxFileBrowserEntries).toList(growable: false);
  return {'entries': entries, 'truncated': truncated};
}

class _CoverLoadSemaphore {
  _CoverLoadSemaphore(this.limit);

  static const _maxWaiting = 256;

  final int limit;
  int _active = 0;
  final Queue<Completer<void>> _waiting = Queue<Completer<void>>();

  Future<T?> withPermit<T>(Future<T> Function() operation) async {
    while (_active >= limit && _waiting.length >= _maxWaiting) {
      // Keep requests beyond the bounded queue alive instead of completing
      // them with null; a FutureBuilder would otherwise retain that miss and
      // never ask for the same tile again.
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    if (_active >= limit) {
      final permit = Completer<void>();
      _waiting.addLast(permit);
      await permit.future;
    } else {
      _active++;
    }
    try {
      return await operation();
    } finally {
      if (_waiting.isEmpty) {
        _active--;
      } else {
        _waiting.removeFirst().complete();
      }
    }
  }
}

const _thumbnailSourceMaxBytes = 48 * 1024 * 1024;

Future<Uint8List?> _readEpubCoverBytes(String epubPath) async {
  try {
    final metadata = await EpubParser.parseMetadataOnly(
      epubPath,
      inspectVerticalWritingMode: false,
    );
    final relativePath = metadata.coverImageRelativePath;
    if (relativePath != null) {
      final bytes = await EpubParser.extractCoverImageBytes(
        epubPath,
        relativePath,
        maxBytes: _thumbnailSourceMaxBytes,
      );
      if (bytes != null) return Uint8List.fromList(bytes);
    }
  } catch (_) {
    // Some EPUBs have incomplete metadata; the caller searches ZIP entries.
  }
  return null;
}

Future<Map<String, Uint8List>?> _readArchiveCover(String archivePath) async {
  final paths = CbzParser.coverCandidates(
    (await CbzParser.listImageEntryPaths(archivePath)).where(
      (path) =>
          !path.split('/').any((part) => part.toLowerCase() == '__macosx'),
    ),
  );
  for (final imagePath in paths.take(128)) {
    try {
      final bytes = await CbzParser.readImageEntryBytes(
        archivePath,
        imagePath,
        maxBytes: _thumbnailSourceMaxBytes,
      );
      if (bytes == null) continue;
      final thumbnail = _makeCoverThumbnail(bytes);
      if (thumbnail != null) return {'thumbnail': thumbnail};

      // AVIF is unsupported by `image`; high-resolution images can also exceed
      // its safe full-decode limit. Let Flutter's platform codec downsample
      // those bounded sources on the UI isolate.
      final dimensions = readSafeImageDimensionsFromBytes(bytes);
      final pixelCount = dimensions == null
          ? 0
          : dimensions.width * dimensions.height;
      final needsPlatformCodec =
          p.extension(imagePath).toLowerCase() == '.avif' ||
          pixelCount > 16000000;
      if (needsPlatformCodec && pixelCount > 0 && pixelCount <= 64000000) {
        return {'source': bytes};
      }
    } catch (_) {
      // A damaged or unsupported first page must not hide later candidates.
      continue;
    }
  }
  return null;
}

Uint8List? _encodeCoverThumbnail(img.Image decoded) {
  final longestEdge = decoded.width > decoded.height
      ? decoded.width
      : decoded.height;
  final image = longestEdge > 320
      ? img.copyResize(
          decoded,
          width: (decoded.width * 320 / longestEdge).round().clamp(1, 320),
          height: (decoded.height * 320 / longestEdge).round().clamp(1, 320),
          interpolation: img.Interpolation.average,
        )
      : decoded;
  final thumbnail = img.encodeJpg(image, quality: 72);
  if (thumbnail.length <= 192 * 1024) return Uint8List.fromList(thumbnail);
  final imageLongestEdge = image.width > image.height
      ? image.width
      : image.height;
  final smaller = img.copyResize(
    image,
    width: (image.width * 240 / imageLongestEdge).round().clamp(1, 240),
    height: (image.height * 240 / imageLongestEdge).round().clamp(1, 240),
    interpolation: img.Interpolation.average,
  );
  final compact = img.encodeJpg(smaller, quality: 68);
  if (compact.length <= 192 * 1024) return Uint8List.fromList(compact);
  final smallest = img.copyResize(
    image,
    width: (image.width * 160 / imageLongestEdge).round().clamp(1, 160),
    height: (image.height * 160 / imageLongestEdge).round().clamp(1, 160),
    interpolation: img.Interpolation.average,
  );
  final smallestJpeg = img.encodeJpg(smallest, quality: 60);
  return smallestJpeg.length <= 192 * 1024
      ? Uint8List.fromList(smallestJpeg)
      : null;
}

Uint8List? _makeCoverThumbnail(Uint8List bytes) {
  final dimensions = readSafeImageDimensionsFromBytes(bytes);
  if (dimensions != null && dimensions.width * dimensions.height > 16000000) {
    return null;
  }
  // Avoid an unbounded decode when an image format has no cheap header
  // parser. TIFF dimensions are read directly by CbzParser.
  if (dimensions == null && bytes.length > 2 * 1024 * 1024) return null;
  final decoded = img.decodeImage(bytes);
  if (decoded == null) return null;
  return _encodeCoverThumbnail(decoded);
}

Future<Uint8List?> _makeCoverThumbnailFromBytes(Uint8List bytes) async {
  if (_looksLikeSvg(bytes)) return _makeSvgCoverThumbnail(bytes);
  try {
    final thumbnail = await compute(_makeCoverThumbnail, bytes);
    if (thumbnail != null) return thumbnail;
  } catch (_) {
    // Fall through to Flutter's platform codec for formats it can decode.
  }
  return _makeCoverThumbnailWithPlatformCodec(bytes);
}

bool _looksLikeSvg(Uint8List bytes) {
  final prefix = bytes.length > 2048 ? bytes.sublist(0, 2048) : bytes;
  final text = String.fromCharCodes(prefix).toLowerCase();
  return text.contains('<svg');
}

Future<Uint8List?> _makeSvgCoverThumbnail(Uint8List bytes) async {
  if (bytes.isEmpty || bytes.length > 2 * 1024 * 1024) return null;
  PictureInfo? pictureInfo;
  ui.Image? image;
  try {
    pictureInfo = await vg.loadPicture(SvgBytesLoader(bytes), null);
    final size = pictureInfo.size;
    if (!size.width.isFinite ||
        !size.height.isFinite ||
        size.width <= 0 ||
        size.height <= 0 ||
        size.width > 10000 ||
        size.height > 10000) {
      return null;
    }
    final longestEdge = size.width > size.height ? size.width : size.height;
    final scale = 320 / longestEdge;
    final width = (size.width * scale).round().clamp(1, 320).toInt();
    final height = (size.height * scale).round().clamp(1, 320).toInt();
    image = await pictureInfo.picture.toImage(width, height);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) return null;
    final png = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    return compute(_makeCoverThumbnail, png);
  } catch (_) {
    return null;
  } finally {
    image?.dispose();
    pictureInfo?.picture.dispose();
  }
}

Future<Uint8List?> _makeCoverThumbnailWithPlatformCodec(Uint8List bytes) async {
  final dimensions = readSafeImageDimensionsFromBytes(bytes);
  if (dimensions == null || dimensions.width * dimensions.height > 64000000) {
    return null;
  }

  final scale =
      320 /
      (dimensions.width > dimensions.height
          ? dimensions.width
          : dimensions.height);
  final targetWidth = (dimensions.width * scale).round().clamp(1, 320).toInt();
  final targetHeight = (dimensions.height * scale)
      .round()
      .clamp(1, 320)
      .toInt();
  ui.Codec? codec;
  ui.Image? image;
  try {
    codec = await ui.instantiateImageCodec(
      bytes,
      targetWidth: targetWidth,
      targetHeight: targetHeight,
      allowUpscaling: false,
    );
    image = (await codec.getNextFrame()).image;
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) return null;
    final pngBytes = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    final decoded = img.decodePng(pngBytes);
    return decoded == null ? null : _encodeCoverThumbnail(decoded);
  } catch (_) {
    return null;
  } finally {
    image?.dispose();
    codec?.dispose();
  }
}

class _CoverScanBudget {
  int remaining = 512;

  bool take() {
    if (remaining <= 0) return false;
    remaining--;
    return true;
  }
}

/// A local file manager presented as a bookshelf. Books are linked from their
/// original paths; opening one does not copy it into the app's library.
class FilesScreen extends ConsumerStatefulWidget {
  const FilesScreen({super.key});

  @override
  ConsumerState<FilesScreen> createState() => _FilesScreenState();
}

class _FilesScreenState extends ConsumerState<FilesScreen> {
  static const _rootPathPreference = 'files_tab.root_path';
  static const _currentPathPreference = 'files_tab.current_path';
  static const _archiveExtensions = {
    '.zip',
    '.cbz',
    '.rar',
    '.cbr',
    '.7z',
    '.cb7',
    '.lzh',
    '.lha',
  };
  static const _bookExtensions = {
    '.epub',
    '.txt',
    '.pdf',
    ...kindleBookExtensions,
    ...audioBookExtensions,
  };

  String? _rootPath;
  String? _currentPath;
  List<FileSystemEntity> _entries = const [];
  Map<String, FileBrowserEntryMetadata> _entryMetadata = const {};
  bool _loading = false;
  bool _searchOpen = false;
  String _searchQuery = '';
  _FilesFilter _fileFilter = _FilesFilter.all;
  final _searchController = TextEditingController();
  int _folderGeneration = 0;
  final _browserCache = FileBrowserCache();
  final _coverSemaphore = _CoverLoadSemaphore(1);
  final Map<String, Future<Uint8List?>> _coverLoads = {};
  final Set<String> _adding = {};

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    unawaited(_restoreLocation());
  }

  Future<void> _restoreLocation() async {
    setState(() => _loading = true);
    try {
      final preferences = await SharedPreferences.getInstance();
      final savedRoot = preferences.getString(_rootPathPreference);
      final savedCurrent = preferences.getString(_currentPathPreference);
      String? restorePath;
      if (savedRoot != null) {
        _rootPath = savedRoot;
        restorePath = savedCurrent ?? savedRoot;
      } else if (Platform.isAndroid) {
        const storageRoot = '/storage/emulated/0';
        _rootPath = storageRoot;
        restorePath = storageRoot;
      } else if (Platform.isLinux) {
        final home = Platform.environment['HOME'];
        if (home != null && await Directory(home).exists()) {
          _rootPath = home;
          restorePath = home;
        }
      }
      if (restorePath != null && mounted) {
        _currentPath = restorePath;
        await _loadCachedDirectory(restorePath);
      }
    } catch (error) {
      if (mounted) _showError(error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<bool> _ensureAndroidStorageAccess() async {
    if (!Platform.isAndroid || await AndroidSafService.hasAllFilesAccess()) {
      return true;
    }
    if (!mounted) return false;
    final allow = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(dialogContext.l10n.foldersAllFilesAccessTitle),
        content: Text(dialogContext.l10n.foldersAllFilesAccessBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(dialogContext.l10n.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(dialogContext.l10n.foldersAllFilesAccessAllow),
          ),
        ],
      ),
    );
    if (allow != true || !mounted) return false;
    return AndroidSafService.requestAllFilesAccess();
  }

  Future<void> _chooseDirectory() async {
    try {
      String? path;
      if (Platform.isAndroid) {
        if (!await _ensureAndroidStorageAccess() || !mounted) return;
        final access = await AndroidSafService.pickDirectory();
        if (access != null) {
          path = await AndroidSafService.filePathForTree(access.treeUri);
        }
      } else if (Platform.isIOS) {
        path = await const MethodChannel(
          'mekuru/ios_files',
        ).invokeMethod<String>('pickFolder');
      } else {
        path = await FilePicker.getDirectoryPath();
      }
      if (path != null) await _setDirectory(path, resetRoot: true);
    } catch (error) {
      if (mounted) _showError(error);
    }
  }

  Future<void> _setDirectory(
    String path, {
    bool resetRoot = false,
    bool persist = true,
  }) async {
    if (!mounted) return;
    final normalizedPath = Directory(path).path;
    if (resetRoot || _rootPath == null) _rootPath = normalizedPath;
    final rootPath = _rootPath!;
    _searchController.clear();
    _searchQuery = '';
    _searchOpen = false;
    _folderGeneration++;
    _coverLoads.clear();
    setState(() {
      _currentPath = normalizedPath;
      _entries = const [];
      _entryMetadata = const {};
      _loading = true;
    });
    if (persist) {
      try {
        final preferences = await SharedPreferences.getInstance();
        await preferences.setString(_rootPathPreference, rootPath);
        await preferences.setString(_currentPathPreference, normalizedPath);
      } catch (_) {
        // Folder browsing remains available if preference storage fails.
      }
    }
    if (!mounted) return;
    await _loadCachedDirectory(normalizedPath);
  }

  Future<void> _loadCachedDirectory(String path) async {
    var shouldLoadMissingDirectory = false;
    try {
      final snapshot = await _browserCache.readDirectory(path);
      if (!mounted || path != _currentPath) return;
      final metadata = snapshot?.entries ?? const <FileBrowserEntryMetadata>[];
      shouldLoadMissingDirectory = snapshot == null;
      setState(() {
        _entries = metadata
            .map<FileSystemEntity>(
              (entry) =>
                  entry.isDirectory ? Directory(entry.path) : File(entry.path),
            )
            .toList(growable: false);
        _entryMetadata = {for (final entry in metadata) entry.path: entry};
        _loading = shouldLoadMissingDirectory;
      });
      if (snapshot?.truncated == true) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.l10n.filesListTruncated)),
        );
      }
    } catch (error) {
      if (mounted) _showError(error);
    } finally {
      if (mounted && path == _currentPath && !shouldLoadMissingDirectory) {
        setState(() => _loading = false);
      }
    }
    if (shouldLoadMissingDirectory && mounted && path == _currentPath) {
      await _refreshCurrentDirectory(autoLoad: true);
    }
  }

  Future<void> _refreshCurrentDirectory({bool autoLoad = false}) async {
    final path = _currentPath;
    if (path == null || (_loading && !autoLoad)) return;
    final hasAccess = await _ensureAndroidStorageAccess();
    if (!mounted) return;
    if (path != _currentPath) return;
    if (!hasAccess) {
      if (autoLoad) setState(() => _loading = false);
      return;
    }
    final generation = ++_folderGeneration;
    _coverLoads.clear();
    setState(() {
      _loading = true;
    });
    try {
      final result = await compute(_scanFileBrowserDirectory, path);
      if (!mounted || path != _currentPath || generation != _folderGeneration) {
        return;
      }
      final values = (result['entries'] as List).cast<Map>();
      final metadata = values
          .map(
            (value) => FileBrowserEntryMetadata.fromJson(
              Map<String, dynamic>.from(value),
            ),
          )
          .map(
            // Use the source directory's own mtime as a stable thumbnail
            // revision. A timestamp generated on each scan made valid covers
            // unreachable as soon as the folder was refreshed.
            (entry) => entry.withThumbnailRevision(
              entry.isDirectory ? entry.modifiedMs : 0,
            ),
          )
          .toList(growable: false);
      final snapshot = FileBrowserDirectorySnapshot(
        path: path,
        entries: metadata,
        truncated: result['truncated'] == true,
        scannedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
      await _browserCache.writeDirectory(snapshot);
      if (!mounted || path != _currentPath || generation != _folderGeneration) {
        return;
      }
      _coverLoads.clear();
      setState(() {
        _entries = metadata
            .map<FileSystemEntity>(
              (entry) =>
                  entry.isDirectory ? Directory(entry.path) : File(entry.path),
            )
            .toList(growable: false);
        _entryMetadata = {for (final entry in metadata) entry.path: entry};
      });
      if (snapshot.truncated) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.l10n.filesListTruncated)),
        );
      }
    } catch (error) {
      if (mounted && path == _currentPath) _showError(error);
    } finally {
      if (mounted && path == _currentPath) setState(() => _loading = false);
    }
  }

  Future<void> _openParent() async {
    final path = _currentPath;
    if (path == null) return;
    final parent = Directory(path).parent.path;
    if (p.equals(parent, path)) return;
    await _setDirectory(parent);
  }

  Future<void> _openEntry(FileSystemEntity entry) async {
    if (entry is Directory) {
      await _setDirectory(entry.path);
      return;
    }
    await _addAndOpen(entry.path);
  }

  Future<void> _addAndOpen(String path, {bool asFolder = false}) async {
    if (!_adding.add(path)) return;
    setState(() {});
    try {
      final repo = ref.read(bookRepositoryProvider);
      final ext = p.extension(path).toLowerCase();
      Book? book;
      if (asFolder) {
        book = await repo.addExternalImageFolder(
          sourcePath: path,
          title: p.basename(path),
        );
      } else if (_bookExtensions.contains(ext)) {
        book = switch (ext) {
          '.pdf' => await repo.addExternalLinkedPdf(path),
          _ when audioBookExtensions.contains(ext) =>
            await repo.addExternalLinkedAudioBook(path),
          _ => await repo.addExternalLinkedBook(path),
        };
      } else if (_archiveExtensions.contains(ext)) {
        book = await repo.addExternalLinkedArchive(sourcePath: path);
      } else if (CbzParser.isImageFile(path)) {
        book = await repo.addExternalImageFolder(
          sourcePath: p.dirname(path),
          title: p.basename(p.dirname(path)),
        );
      }
      if (book == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(context.l10n.foldersNoNewLinkedBooks)),
          );
        }
        return;
      }
      await ref
          .read(collectionRepositoryProvider)
          .assignBooksToLibrary(
            bookIds: {book.id},
            targetLibraryId: ref.read(activeLibraryCategoryProvider),
          );
      if (!mounted) return;
      openBookReader(Navigator.of(context), book);
    } catch (error) {
      if (mounted) _showError(error);
    } finally {
      _adding.remove(path);
      if (mounted) setState(() {});
    }
  }

  Future<Uint8List?> _archiveCoverForPath(String path) async {
    final result = await compute(_readArchiveCover, path);
    final thumbnail = result?['thumbnail'];
    if (thumbnail != null) return thumbnail;
    final source = result?['source'];
    return source == null ? null : _makeCoverThumbnailFromBytes(source);
  }

  Future<Uint8List?> _coverFor(
    FileSystemEntity entity, {
    int depth = 0,
    required _CoverScanBudget budget,
  }) async {
    if (depth > 16) return null;
    if (entity is Directory) {
      final files = <File>[];
      final directories = <Directory>[];
      var scanned = 0;
      try {
        await for (final child in entity.list(followLinks: false)) {
          if (p.basename(child.path).startsWith('.')) continue;
          scanned++;
          if (child is File && _isCoverSourceFile(child.path)) {
            files.add(child);
          } else if (child is Directory) {
            directories.add(child);
          }
          if (scanned >= 2048) break;
        }
      } on FileSystemException {
        // Use any readable entries collected before an inaccessible child.
      }
      int compareByName(FileSystemEntity a, FileSystemEntity b) {
        return p
            .basename(a.path)
            .toLowerCase()
            .compareTo(p.basename(b.path).toLowerCase());
      }

      files.sort(compareByName);
      directories.sort(compareByName);
      final children = <FileSystemEntity>[
        ...files.take(256),
        ...directories.take(256),
      ];
      for (final child in children.take(512)) {
        if (!budget.take()) return null;
        final cover = await _coverFor(child, depth: depth + 1, budget: budget);
        if (cover != null) return cover;
      }
      return null;
    }
    if (entity is! File) return null;
    final ext = p.extension(entity.path).toLowerCase();
    try {
      if (CbzParser.isImageFile(entity.path)) {
        if (await entity.length() > _thumbnailSourceMaxBytes) return null;
        return await _makeCoverThumbnailFromBytes(await entity.readAsBytes());
      }
      if (ext == '.epub') {
        final bytes = await compute(_readEpubCoverBytes, entity.path);
        if (bytes != null) {
          final thumbnail = await _makeCoverThumbnailFromBytes(bytes);
          if (thumbnail != null) return thumbnail;
        }
        // Some EPUBs do not declare a cover, or point to a broken cover asset.
        return await _archiveCoverForPath(entity.path);
      }
      if (isKindleBookPath(entity.path)) {
        final metadata = await readKindleMetadataFromFile(entity.path);
        final bytes = metadata['coverBytes'] as Uint8List?;
        return bytes == null ? null : _makeCoverThumbnailFromBytes(bytes);
      }
      if (_archiveExtensions.contains(ext)) {
        return await _archiveCoverForPath(entity.path);
      }
      if (ext == '.pdf') {
        final pdf = await PdfPages.open(entity.path);
        try {
          if (pdf.pageCount == 0) return null;
          final bytes = await pdf.renderBytes(0, widthPx: 512);
          return await _makeCoverThumbnailFromBytes(bytes);
        } finally {
          await pdf.close();
        }
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  Future<Uint8List?> _coverForEntry(FileSystemEntity entry) async {
    final existing = _coverLoads.remove(entry.path);
    if (existing != null) {
      _coverLoads[entry.path] = existing;
      return existing;
    }
    // Capture the source revision before waiting for the bounded worker so a
    // preview that starts here can write under its original cache key even if
    // the user navigates while it is decoding.
    final metadata = _entryMetadata[entry.path];
    final generation = _folderGeneration;
    final future = _coverSemaphore.withPermit(() async {
      if (!mounted || generation != _folderGeneration) return null;
      try {
        if (metadata != null) {
          final cached = await _browserCache.readThumbnail(metadata);
          if (cached != null) return Uint8List.fromList(cached);
        }
        final thumbnail = await _coverFor(entry, budget: _CoverScanBudget());
        if (thumbnail != null && metadata != null) {
          // The source key includes its file revision. Finish the persistent
          // write even if the user navigated away while decoding completed.
          final saved = await _browserCache.writeThumbnail(metadata, thumbnail);
          if (!saved) return null;
        } else if (thumbnail != null) {
          // Without a stable source revision there is no reliable cache key,
          // so do not expose a preview that would vanish on the next visit.
          return null;
        }
        return thumbnail;
      } catch (_) {
        return null;
      }
    });
    _coverLoads[entry.path] = future;
    // Keep memory bounded while scrolling through large storage roots.
    if (_coverLoads.length > 96) _coverLoads.remove(_coverLoads.keys.first);
    return future;
  }

  void _showError(Object error) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          context.l10n.libraryCouldNotReadFolder(details: '$error'),
        ),
      ),
    );
  }

  List<FileSystemEntity> get _visibleEntries {
    final query = _searchQuery.trim().toLowerCase();
    return _entries
        .where((entry) {
          if (query.isNotEmpty &&
              !p.basename(entry.path).toLowerCase().contains(query)) {
            return false;
          }
          if (entry is Directory) {
            return _fileFilter == _FilesFilter.all ||
                _fileFilter == _FilesFilter.folders;
          }
          if (entry is! File) return false;
          final extension = p.extension(entry.path).toLowerCase();
          return switch (_fileFilter) {
            _FilesFilter.all => true,
            _FilesFilter.folders => false,
            _FilesFilter.books =>
              _bookExtensions.contains(extension) &&
                  !audioBookExtensions.contains(extension),
            _FilesFilter.archives => _archiveExtensions.contains(extension),
            _FilesFilter.images => CbzParser.isImageFile(entry.path),
            _FilesFilter.audio => audioBookExtensions.contains(extension),
          };
        })
        .toList(growable: false);
  }

  void _toggleSearch() {
    if (_searchOpen) {
      _searchController.clear();
      _searchQuery = '';
      FocusManager.instance.primaryFocus?.unfocus();
    }
    setState(() => _searchOpen = !_searchOpen);
  }

  @override
  Widget build(BuildContext context) {
    final path = _currentPath;
    final configuredColumns = ref.watch(filesColumnsProvider);
    final theme = Theme.of(context);
    final visibleEntries = _visibleEntries;
    final hasParent =
        path != null && !p.equals(path, Directory(path).parent.path);
    return PopScope<Object?>(
      canPop: !hasParent,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && hasParent && !_loading) unawaited(_openParent());
      },
      child: Scaffold(
        appBar: AppBar(
          leading: hasParent
              ? IconButton(
                  tooltip: context.l10n.foldersParentFolder,
                  onPressed: _loading ? null : _openParent,
                  icon: const Icon(Icons.arrow_back),
                )
              : null,
          title: Text(context.l10n.navFiles),
          actions: [
            if (path != null)
              IconButton(
                tooltip: _searchOpen
                    ? context.l10n.commonCancel
                    : context.l10n.commonSearch,
                onPressed: _loading ? null : _toggleSearch,
                icon: Icon(_searchOpen ? Icons.close : Icons.search),
              ),
            IconButton(
              tooltip: context.l10n.filesRefresh,
              onPressed: _loading || path == null
                  ? null
                  : _refreshCurrentDirectory,
              icon: const Icon(Icons.refresh),
            ),
            IconButton(
              tooltip: context.l10n.foldersBrowseTitle,
              onPressed: _loading ? null : _chooseDirectory,
              icon: const Icon(Icons.folder_open),
            ),
          ],
        ),
        body: path == null
            ? Center(
                child: FilledButton.icon(
                  onPressed: _loading ? null : _chooseDirectory,
                  icon: const Icon(Icons.folder_open),
                  label: Text(context.l10n.foldersBrowseTitle),
                ),
              )
            : Column(
                children: [
                  Material(
                    color: theme.colorScheme.surfaceContainerLow,
                    child: ListTile(
                      dense: true,
                      leading: const Icon(Icons.folder_open),
                      title: Text(
                        path,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: _chooseDirectory,
                    ),
                  ),
                  if (_searchOpen)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                      child: TextField(
                        controller: _searchController,
                        autofocus: true,
                        textInputAction: TextInputAction.search,
                        onChanged: (value) =>
                            setState(() => _searchQuery = value),
                        decoration: InputDecoration(
                          hintText: context.l10n.filesSearchHint,
                          prefixIcon: const Icon(Icons.search),
                          suffixIcon: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (_searchQuery.isNotEmpty)
                                IconButton(
                                  tooltip: context.l10n.commonClearSearch,
                                  onPressed: () {
                                    _searchController.clear();
                                    setState(() => _searchQuery = '');
                                  },
                                  icon: const Icon(Icons.clear),
                                ),
                              PopupMenuButton<_FilesFilter>(
                                tooltip: context.l10n.filesFilterTitle,
                                initialValue: _fileFilter,
                                onSelected: (filter) =>
                                    setState(() => _fileFilter = filter),
                                itemBuilder: (context) => [
                                  CheckedPopupMenuItem(
                                    value: _FilesFilter.all,
                                    checked: _fileFilter == _FilesFilter.all,
                                    child: Text(context.l10n.filesFilterAll),
                                  ),
                                  CheckedPopupMenuItem(
                                    value: _FilesFilter.folders,
                                    checked:
                                        _fileFilter == _FilesFilter.folders,
                                    child: Text(
                                      context.l10n.filesFilterFolders,
                                    ),
                                  ),
                                  CheckedPopupMenuItem(
                                    value: _FilesFilter.books,
                                    checked: _fileFilter == _FilesFilter.books,
                                    child: Text(context.l10n.filesFilterBooks),
                                  ),
                                  CheckedPopupMenuItem(
                                    value: _FilesFilter.archives,
                                    checked:
                                        _fileFilter == _FilesFilter.archives,
                                    child: Text(
                                      context.l10n.filesFilterArchives,
                                    ),
                                  ),
                                  CheckedPopupMenuItem(
                                    value: _FilesFilter.images,
                                    checked: _fileFilter == _FilesFilter.images,
                                    child: Text(context.l10n.filesFilterImages),
                                  ),
                                  CheckedPopupMenuItem(
                                    value: _FilesFilter.audio,
                                    checked: _fileFilter == _FilesFilter.audio,
                                    child: Text(context.l10n.filesFilterAudio),
                                  ),
                                ],
                                icon: const Icon(Icons.filter_list),
                              ),
                            ],
                          ),
                          border: const OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                  if (_loading) const LinearProgressIndicator(),
                  Expanded(
                    child: visibleEntries.isEmpty && !_loading
                        ? Center(
                            child: Text(
                              _entries.isEmpty
                                  ? context.l10n.foldersFolderEmpty
                                  : context.l10n.filesNoMatches,
                            ),
                          )
                        : LayoutBuilder(
                            builder: (context, constraints) {
                              final columns = configuredColumns == 0
                                  ? (constraints.maxWidth / 132).floor().clamp(
                                      2,
                                      5,
                                    )
                                  : configuredColumns;
                              return GridView.builder(
                                padding: const EdgeInsets.fromLTRB(
                                  12,
                                  12,
                                  12,
                                  24,
                                ),
                                gridDelegate:
                                    SliverGridDelegateWithFixedCrossAxisCount(
                                      crossAxisCount: columns,
                                      crossAxisSpacing: 12,
                                      mainAxisSpacing: 12,
                                      childAspectRatio: 0.67,
                                    ),
                                itemCount: visibleEntries.length,
                                itemBuilder: (context, index) {
                                  final entry = visibleEntries[index];
                                  final isDirectory = entry is Directory;
                                  final name = p.basename(entry.path);
                                  final busy = _adding.contains(entry.path);
                                  return InkWell(
                                    key: ValueKey(entry.path),
                                    borderRadius: BorderRadius.circular(12),
                                    onTap: _loading || busy
                                        ? null
                                        : () => _openEntry(entry),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        Expanded(
                                          child: ClipRRect(
                                            borderRadius: BorderRadius.circular(
                                              12,
                                            ),
                                            child: Stack(
                                              fit: StackFit.expand,
                                              children: [
                                                Container(
                                                  color: theme
                                                      .colorScheme
                                                      .surfaceContainerHighest,
                                                ),
                                                FutureBuilder<Uint8List?>(
                                                  future: _coverForEntry(entry),
                                                  builder: (context, snapshot) {
                                                    final bytes = snapshot.data;
                                                    if (bytes == null) {
                                                      return Center(
                                                        child: Icon(
                                                          isDirectory
                                                              ? Icons.folder
                                                              : _iconFor(name),
                                                          size: 40,
                                                          color: theme
                                                              .colorScheme
                                                              .onSurfaceVariant
                                                              .withValues(
                                                                alpha: 0.7,
                                                              ),
                                                        ),
                                                      );
                                                    }
                                                    return Image.memory(
                                                      bytes,
                                                      fit: BoxFit.cover,
                                                      gaplessPlayback: true,
                                                      errorBuilder: (_, _, _) =>
                                                          Center(
                                                            child: Icon(
                                                              isDirectory
                                                                  ? Icons.folder
                                                                  : _iconFor(
                                                                      name,
                                                                    ),
                                                              size: 40,
                                                              color: theme
                                                                  .colorScheme
                                                                  .onSurfaceVariant,
                                                            ),
                                                          ),
                                                    );
                                                  },
                                                ),
                                                if (isDirectory)
                                                  Positioned(
                                                    right: 6,
                                                    top: 6,
                                                    child: DecoratedBox(
                                                      decoration: BoxDecoration(
                                                        color: theme
                                                            .colorScheme
                                                            .surface
                                                            .withValues(
                                                              alpha: 0.9,
                                                            ),
                                                        shape: BoxShape.circle,
                                                      ),
                                                      child: const Padding(
                                                        padding: EdgeInsets.all(
                                                          6,
                                                        ),
                                                        child: Icon(
                                                          Icons.folder,
                                                          size: 18,
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                if (isDirectory)
                                                  Positioned(
                                                    left: 4,
                                                    top: 4,
                                                    child: Material(
                                                      color: theme
                                                          .colorScheme
                                                          .surface
                                                          .withValues(
                                                            alpha: 0.9,
                                                          ),
                                                      shape:
                                                          const CircleBorder(),
                                                      child: IconButton(
                                                        visualDensity:
                                                            VisualDensity
                                                                .compact,
                                                        tooltip: context
                                                            .l10n
                                                            .foldersLinkCurrentFolder,
                                                        onPressed:
                                                            busy || _loading
                                                            ? null
                                                            : () => _addAndOpen(
                                                                entry.path,
                                                                asFolder: true,
                                                              ),
                                                        icon: const Icon(
                                                          Icons.library_add,
                                                          size: 18,
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                if (busy)
                                                  const Center(
                                                    child:
                                                        CircularProgressIndicator(),
                                                  ),
                                              ],
                                            ),
                                          ),
                                        ),
                                        const SizedBox(height: 6),
                                        Text(
                                          name,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          textAlign: TextAlign.center,
                                          style: theme.textTheme.labelMedium,
                                        ),
                                      ],
                                    ),
                                  );
                                },
                              );
                            },
                          ),
                  ),
                ],
              ),
      ),
    );
  }

  IconData _iconFor(String name) => switch (p.extension(name).toLowerCase()) {
    '.epub' ||
    '.txt' ||
    '.mobi' ||
    '.prc' ||
    '.azw' ||
    '.azw3' ||
    '.kf8' => Icons.menu_book_outlined,
    '.pdf' => Icons.picture_as_pdf_outlined,
    _ when isAudioBookPath(name) => Icons.headphones_outlined,
    '.zip' ||
    '.cbz' ||
    '.rar' ||
    '.cbr' ||
    '.7z' ||
    '.cb7' ||
    '.lzh' ||
    '.lha' => Icons.archive_outlined,
    _ => Icons.image_outlined,
  };
}
