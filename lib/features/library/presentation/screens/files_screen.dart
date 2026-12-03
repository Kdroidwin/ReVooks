import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image/image.dart' as img;
import 'package:mekuru/core/platform/android_saf_service.dart';
import 'package:mekuru/core/database/database_provider.dart' show Book;
import 'package:mekuru/features/library/data/services/file_browser_cache.dart';
import 'package:mekuru/features/library/data/services/epub_parser.dart';
import 'package:mekuru/features/library/presentation/providers/library_providers.dart';
import 'package:mekuru/features/manga/data/services/cbz_parser.dart';
import 'package:mekuru/features/manga/data/services/pdf_pages.dart';
import 'package:mekuru/l10n/l10n.dart';
import 'package:mekuru/shared/utils/app_routes.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

const _fileBrowserBookExtensions = {'.epub', '.txt', '.pdf'};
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

  static const _maxWaiting = 48;

  final int limit;
  int _active = 0;
  final Queue<Completer<void>> _waiting = Queue<Completer<void>>();

  Future<T?> withPermit<T>(Future<T> Function() operation) async {
    if (_active >= limit) {
      if (_waiting.length >= _maxWaiting) return null;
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

Future<Uint8List?> _readEpubCover(String epubPath) async {
  final metadata = await EpubParser.parseMetadataOnly(epubPath);
  final relativePath = metadata.coverImageRelativePath;
  if (relativePath == null) return null;
  final bytes = await EpubParser.extractCoverImageBytes(epubPath, relativePath);
  return bytes == null ? null : _makeCoverThumbnail(Uint8List.fromList(bytes));
}

Future<Uint8List?> _readArchiveCover(String archivePath) async {
  final bytes = await CbzParser.readCoverImageBytes(archivePath);
  return bytes == null ? null : _makeCoverThumbnail(bytes);
}

Uint8List? _makeCoverThumbnail(Uint8List bytes) {
  final dimensions = readSafeImageDimensionsFromBytes(bytes);
  if (dimensions != null && dimensions.width * dimensions.height > 16000000) {
    return null;
  }
  // Avoid an unbounded decode when an image format has no cheap header
  // parser. Large TIFF and malformed image files can use the placeholder.
  if (dimensions == null && bytes.length > 2 * 1024 * 1024) return null;
  final decoded = img.decodeImage(bytes);
  if (decoded == null) return null;
  final longestEdge =
      decoded.width > decoded.height ? decoded.width : decoded.height;
  final image =
      longestEdge > 320
          ? img.copyResize(
            decoded,
            width: (decoded.width * 320 / longestEdge).round().clamp(1, 320),
            height: (decoded.height * 320 / longestEdge).round().clamp(1, 320),
            interpolation: img.Interpolation.average,
          )
          : decoded;
  final thumbnail = img.encodeJpg(image, quality: 72);
  if (thumbnail.length <= 96 * 1024) return Uint8List.fromList(thumbnail);
  final imageLongestEdge =
      image.width > image.height ? image.width : image.height;
  final smaller = img.copyResize(
    image,
    width: (image.width * 240 / imageLongestEdge).round().clamp(1, 240),
    height: (image.height * 240 / imageLongestEdge).round().clamp(1, 240),
    interpolation: img.Interpolation.average,
  );
  final compact = img.encodeJpg(smaller, quality: 68);
  return compact.length <= 96 * 1024 ? Uint8List.fromList(compact) : null;
}

class _CoverScanBudget {
  int remaining = 100;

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
  static const _bookExtensions = {'.epub', '.txt', '.pdf'};

  String? _rootPath;
  String? _currentPath;
  List<FileSystemEntity> _entries = const [];
  Map<String, FileBrowserEntryMetadata> _entryMetadata = const {};
  bool _loading = false;
  bool _needsRefresh = true;
  bool _sourceThumbReadsEnabled = false;
  int _folderGeneration = 0;
  final _browserCache = FileBrowserCache();
  final _coverSemaphore = _CoverLoadSemaphore(1);
  final Map<String, Future<Uint8List?>> _coverLoads = {};
  final Set<String> _adding = {};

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
    _folderGeneration++;
    _coverLoads.clear();
    _sourceThumbReadsEnabled = false;
    setState(() {
      _currentPath = normalizedPath;
      _entries = const [];
      _entryMetadata = const {};
      _needsRefresh = true;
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
    try {
      final snapshot = await _browserCache.readDirectory(path);
      if (!mounted || path != _currentPath) return;
      final metadata = snapshot?.entries ?? const <FileBrowserEntryMetadata>[];
      setState(() {
        _entries = metadata
            .map<FileSystemEntity>(
              (entry) =>
                  entry.isDirectory ? Directory(entry.path) : File(entry.path),
            )
            .toList(growable: false);
        _entryMetadata = {for (final entry in metadata) entry.path: entry};
        _needsRefresh = snapshot == null;
        _loading = false;
      });
      if (snapshot?.truncated == true) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.l10n.filesListTruncated)),
        );
      }
    } catch (error) {
      if (mounted) _showError(error);
    } finally {
      if (mounted && path == _currentPath) setState(() => _loading = false);
    }
  }

  Future<void> _refreshCurrentDirectory() async {
    final path = _currentPath;
    if (path == null || _loading) return;
    if (!await _ensureAndroidStorageAccess() || !mounted) return;
    final generation = ++_folderGeneration;
    _coverLoads.clear();
    setState(() {
      _loading = true;
      _sourceThumbReadsEnabled = false;
    });
    try {
      final result = await compute(_scanFileBrowserDirectory, path);
      if (!mounted || path != _currentPath || generation != _folderGeneration) {
        return;
      }
      final values = (result['entries'] as List).cast<Map>();
      final thumbnailRevision = DateTime.now().microsecondsSinceEpoch;
      final metadata = values
          .map(
            (value) => FileBrowserEntryMetadata.fromJson(
              Map<String, dynamic>.from(value),
            ),
          )
          .map(
            (entry) => entry.withThumbnailRevision(
              entry.isDirectory ? thumbnailRevision : 0,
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
      _sourceThumbReadsEnabled = true;
      setState(() {
        _entries = metadata
            .map<FileSystemEntity>(
              (entry) =>
                  entry.isDirectory ? Directory(entry.path) : File(entry.path),
            )
            .toList(growable: false);
        _entryMetadata = {for (final entry in metadata) entry.path: entry};
        _needsRefresh = false;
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

  Future<Uint8List?> _coverFor(
    FileSystemEntity entity, {
    int depth = 0,
    required _CoverScanBudget budget,
  }) async {
    if (depth > 4) return null;
    if (entity is Directory) {
      final children = <FileSystemEntity>[];
      await for (final child in entity.list(followLinks: false)) {
        if (p.basename(child.path).startsWith('.')) continue;
        children.add(child);
        if (children.length >= 120) break;
      }
      children.sort(
        (a, b) => p
            .basename(a.path)
            .toLowerCase()
            .compareTo(p.basename(b.path).toLowerCase()),
      );
      for (final child in children.take(80)) {
        if (!budget.take()) return null;
        if (child is Directory) {
          final cover = await _coverFor(
            child,
            depth: depth + 1,
            budget: budget,
          );
          if (cover != null) return cover;
        } else if (child is File) {
          final cover = await _coverFor(
            child,
            depth: depth + 1,
            budget: budget,
          );
          if (cover != null) return cover;
        }
      }
      return null;
    }
    if (entity is! File) return null;
    final ext = p.extension(entity.path).toLowerCase();
    try {
      if (CbzParser.isImageFile(entity.path)) {
        if (await entity.length() > 16 * 1024 * 1024) return null;
        return await compute(_makeCoverThumbnail, await entity.readAsBytes());
      }
      if (ext == '.epub') {
        return await compute(_readEpubCover, entity.path);
      }
      if (_archiveExtensions.contains(ext)) {
        return await compute(_readArchiveCover, entity.path);
      }
      if (ext == '.pdf') {
        final pdf = await PdfPages.open(entity.path);
        try {
          if (pdf.pageCount == 0) return null;
          final bytes = await pdf.renderBytes(0, widthPx: 512);
          return await compute(_makeCoverThumbnail, bytes);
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
    final generation = _folderGeneration;
    final future = _coverSemaphore.withPermit(() async {
      if (!mounted || generation != _folderGeneration) return null;
      try {
        final metadata = _entryMetadata[entry.path];
        if (metadata != null) {
          final cached = await _browserCache.readThumbnail(metadata);
          if (cached != null) return Uint8List.fromList(cached);
        }
        if (!_sourceThumbReadsEnabled) return null;
        final thumbnail = await _coverFor(entry, budget: _CoverScanBudget());
        if (thumbnail != null &&
            metadata != null &&
            mounted &&
            generation == _folderGeneration &&
            _sourceThumbReadsEnabled) {
          await _browserCache.writeThumbnail(metadata, thumbnail);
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

  @override
  Widget build(BuildContext context) {
    final path = _currentPath;
    final theme = Theme.of(context);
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
                  if (_loading) const LinearProgressIndicator(),
                  Expanded(
                    child: _entries.isEmpty && !_loading
                        ? Center(
                            child: _needsRefresh
                                ? Text(context.l10n.filesPressRefreshToLoad)
                                : Text(context.l10n.foldersFolderEmpty),
                          )
                        : LayoutBuilder(
                            builder: (context, constraints) {
                              final columns = (constraints.maxWidth / 132)
                                  .floor()
                                  .clamp(2, 5);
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
                                itemCount: _entries.length,
                                itemBuilder: (context, index) {
                                  final entry = _entries[index];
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
    '.epub' || '.txt' => Icons.menu_book_outlined,
    '.pdf' => Icons.picture_as_pdf_outlined,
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
