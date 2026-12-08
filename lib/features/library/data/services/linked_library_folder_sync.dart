import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:mekuru/core/platform/android_saf_service.dart';
import 'package:mekuru/core/database/database_provider.dart' show Book;
import 'package:mekuru/features/library/data/models/collection.dart';
import 'package:mekuru/features/library/data/repositories/book_repository.dart';
import 'package:mekuru/features/library/data/services/audio_book_formats.dart';
import 'package:mekuru/features/library/data/services/kindle_book_formats.dart';
import 'package:mekuru/features/library/data/repositories/collection_repository.dart';
import 'package:mekuru/features/manga/data/services/cbz_parser.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

/// A user-selected folder that acts as a live source for the library.
///
/// The SAF tree URI is the stable source key; [sourcePath] is the local path
/// read directly so linking never stages book files into app storage.
@immutable
class LinkedLibraryFolder {
  const LinkedLibraryFolder({
    required this.treeUri,
    required this.rootName,
    this.targetLibraryId,
    this.sourcePath,
  });

  final String treeUri;
  final String rootName;
  final int? targetLibraryId;

  /// Absolute shared-storage path for direct reads. Null only for older links.
  final String? sourcePath;

  String get key => sourcePath == null ? treeUri : 'path:$sourcePath';

  Map<String, Object?> toJson() => {
    'treeUri': treeUri,
    'rootName': rootName,
    'targetLibraryId': targetLibraryId,
    'sourcePath': sourcePath,
  };

  static LinkedLibraryFolder? fromJson(Object? value) {
    if (value is! Map<String, dynamic> ||
        value['treeUri'] is! String ||
        value['rootName'] is! String) {
      return null;
    }
    return LinkedLibraryFolder(
      treeUri: value['treeUri'] as String,
      rootName: value['rootName'] as String,
      targetLibraryId: (value['targetLibraryId'] as num?)?.toInt(),
      sourcePath: value['sourcePath'] as String?,
    );
  }
}

/// Persists linked folder sources separately from imported book files.
class LinkedLibraryFolderStore {
  static const _key = 'library.linked_folders.v1';

  Future<List<LinkedLibraryFolder>> load() async {
    final preferences = await SharedPreferences.getInstance();
    final raw = preferences.getString(_key);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final byTree = <String, LinkedLibraryFolder>{};
      for (final item in decoded) {
        final folder = LinkedLibraryFolder.fromJson(item);
        if (folder != null) byTree[folder.key] = folder;
      }
      return byTree.values.toList(growable: false);
    } on FormatException {
      return const [];
    }
  }

  Future<void> save(List<LinkedLibraryFolder> folders) async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(
      _key,
      jsonEncode(folders.map((folder) => folder.toJson()).toList()),
    );
  }

  Future<void> upsert(LinkedLibraryFolder folder) async {
    final folders = await load();
    await save([
      for (final existing in folders)
        if (existing.key != folder.key) existing,
      folder,
    ]);
  }

  Future<void> remove(String key) async {
    final folders = await load();
    await save(folders.where((folder) => folder.key != key).toList());
  }
}

/// Keeps linked folders reflected in the same book grid as imported books.
///
/// All-files access enables filesystem watches while the app is running.
/// SAF-only sources are rescanned at startup and whenever the app resumes.
class LinkedLibraryFolderSyncService {
  LinkedLibraryFolderSyncService(this._books, this._collections);

  final BookRepository _books;
  final CollectionRepository _collections;
  final LinkedLibraryFolderStore _store = LinkedLibraryFolderStore();
  final Map<String, _FolderWatch> _watches = {};
  final Map<String, Object> _syncErrors = {};
  final Map<String, Future<int>> _folderSyncs = {};

  bool _syncing = false;
  bool _syncAgain = false;
  bool _disposed = false;
  Future<int>? _activeSync;

  Future<List<LinkedLibraryFolder>> loadFolders() => _store.load();

  Future<int> register(
    LinkedLibraryFolder folder, {
    void Function(String item)? onProgress,
  }) async {
    await _store.upsert(folder);
    try {
      final added = await _syncFolderOnce(folder, onProgress: onProgress);
      _syncErrors.remove(folder.key);
      return added;
    } catch (error) {
      _syncErrors[folder.key] = error;
      throw StateError('Could not read the selected folder: $error');
    }
  }

  /// Adds one external book reference to the library without importing its
  /// file. Selecting an image links the containing image folder as one book.
  Future<int> linkExternalFile(
    String sourcePath, {
    int? targetLibraryId,
  }) async {
    final file = File(sourcePath).absolute;
    if (!await file.exists()) {
      throw FileSystemException(
        'The selected book is no longer available.',
        sourcePath,
      );
    }
    final extension = p.extension(file.path).toLowerCase();
    final Book? book;
    if (audioBookExtensions.contains(extension)) {
      book = await _books.addExternalLinkedAudioBook(file.path);
    } else if (extension == '.epub' ||
        extension == '.txt' ||
        kindleBookExtensions.contains(extension)) {
      book = await _books.addExternalLinkedBook(file.path);
    } else if (const {
      '.zip',
      '.cbz',
      '.rar',
      '.cbr',
      '.7z',
      '.cb7',
      '.lzh',
      '.lha',
    }.contains(extension)) {
      book = await _books.addExternalLinkedArchive(sourcePath: file.path);
    } else if (extension == '.pdf') {
      book = await _books.addExternalLinkedPdf(file.path);
    } else if (CbzParser.isImageFile(file.path)) {
      book = await _books.addExternalImageFolder(
        sourcePath: p.dirname(file.path),
        title: p.basename(p.dirname(file.path)),
      );
    } else {
      throw UnsupportedError('This file type cannot be linked to the library.');
    }
    if (book == null) return 0;
    await _collections.assignBooksToLibrary(
      bookIds: {book.id},
      targetLibraryId: targetLibraryId,
    );
    return 1;
  }

  Future<void> unregister(String key) async {
    await _store.remove(key);
    final watch = _watches.remove(key);
    if (watch != null) await watch.cancel();
  }

  /// Adds new books from every linked root. Existing rows are deduplicated by
  /// their stable SAF URI or absolute source path, so their reading progress
  /// and library placement remain intact.
  Future<int> syncAll() {
    if (_disposed) return Future.value(0);
    if (_syncing) {
      _syncAgain = true;
      return _activeSync ?? Future.value(0);
    }
    _syncing = true;
    final completer = Completer<int>();
    _activeSync = completer.future;
    unawaited(_runSync(completer));
    return completer.future;
  }

  Future<void> _runSync(Completer<int> completer) async {
    var added = 0;
    try {
      do {
        _syncAgain = false;
        final folders = await _store.load();
        for (final folder in folders) {
          try {
            added += await _syncFolderOnce(folder);
            _syncErrors.remove(folder.key);
          } catch (error) {
            _syncErrors[folder.key] = error;
            debugPrint('[LinkedLibraryFolder] Sync failed: $error');
          }
        }
      } while (_syncAgain && !_disposed);
      completer.complete(added);
    } catch (error, stackTrace) {
      completer.completeError(error, stackTrace);
    } finally {
      _syncing = false;
      _activeSync = null;
    }
  }

  Future<int> _syncFolderOnce(
    LinkedLibraryFolder folder, {
    void Function(String item)? onProgress,
  }) {
    final active = _folderSyncs[folder.key];
    if (active != null) return active;

    late final Future<int> tracked;
    tracked = _syncFolder(folder, onProgress: onProgress).whenComplete(() {
      if (identical(_folderSyncs[folder.key], tracked)) {
        _folderSyncs.remove(folder.key);
      }
    });
    _folderSyncs[folder.key] = tracked;
    return tracked;
  }

  Future<int> _syncFolder(
    LinkedLibraryFolder folder, {
    void Function(String item)? onProgress,
  }) async {
    // A Linux directory picker returns an ordinary filesystem path, so the
    // selected Linux directory is directly readable without Android's
    // global storage permission. Keep Android and iOS permission semantics.
    final hasAllFilesAccess =
        folder.sourcePath != null && Platform.isLinux
            ? true
            : await AndroidSafService.hasAllFilesAccess();
    if (folder.sourcePath != null && !hasAllFilesAccess) {
      await _stopWatching(folder.key);
      throw StateError(
        'Allow all-files access to read linked books directly without copying.',
      );
    }
    final directRoot =
        folder.sourcePath ??
        (hasAllFilesAccess
            ? await AndroidSafService.filePathForTree(folder.treeUri)
            : null);
    if (folder.sourcePath != null &&
        !await Directory(folder.sourcePath!).exists()) {
      throw FileSystemException(
        'The linked folder is no longer available.',
        folder.sourcePath,
      );
    }
    if (directRoot == null) {
      await _stopWatching(folder.treeUri);
    } else {
      _watch(folder, directRoot);
    }

    onProgress?.call(folder.rootName);
    final root =
        directRoot == null
            ? await _scanSaf(folder.treeUri, '', onProgress: onProgress)
            : await _scanDirect(directRoot, '', onProgress: onProgress);
    final categories = await _collections.getCollections();
    final libraryIdsByName = <String, int>{
      for (final category in categories)
        if (isLibraryCategoryName(category.name))
          libraryCategoryNameFromStoredName(category.name).trim().toLowerCase():
              category.id,
    };
    final validLibraryIds = libraryIdsByName.values.toSet();
    final rootTarget =
        folder.targetLibraryId != null &&
                validLibraryIds.contains(folder.targetLibraryId)
            ? folder.targetLibraryId
            : null;
    int? libraryFor(String relativePath) {
      final normalized = relativePath.replaceAll('\\', '/');
      final firstSegment = normalized.split('/').first;
      final folderCategory =
          normalized.contains('/') ? firstSegment : folder.rootName;
      return libraryIdsByName[folderCategory.trim().toLowerCase()] ??
          libraryIdsByName[folder.rootName.trim().toLowerCase()] ??
          rootTarget;
    }

    var added = 0;
    Object? firstBookError;
    for (final relativePath in _collect(root, (node) => node.documents)) {
      onProgress?.call(relativePath);
      Book? book;
      try {
        final path = _joinSourcePath(directRoot, relativePath);
        if (audioBookExtensions.contains(
          p.posix.extension(relativePath).toLowerCase(),
        )) {
          book = directRoot == null
              ? await _books.addSafLinkedAudioBook(
                  treeUri: folder.treeUri,
                  relativePath: relativePath,
                )
              : await _books.addExternalLinkedAudioBook(path);
        } else {
          book = directRoot == null
              ? await _books.addSafLinkedBook(
                  treeUri: folder.treeUri,
                  relativePath: relativePath,
                )
              : await _books.addExternalLinkedBook(path);
        }
      } catch (error) {
        firstBookError ??= error;
        debugPrint('[LinkedLibraryFolder] Skipped unreadable book: $error');
        continue;
      }
      if (book == null) continue;
      await _collections.assignBooksToLibrary(
        bookIds: {book.id},
        targetLibraryId: libraryFor(relativePath),
      );
      added++;
    }

    for (final relativePath in _collect(root, (node) => node.pdfs)) {
      onProgress?.call(relativePath);
      // Older SAF-only links cannot expose a stable filesystem path for
      // on-demand PDFium rendering. New linked folders use all-files access
      // and keep the PDF at its original shared-storage path.
      if (directRoot == null) {
        firstBookError ??= UnsupportedError(
          'PDF links require all-files access. Re-link this folder using direct access.',
        );
        continue;
      }
      Book? book;
      try {
        book = await _books.addExternalLinkedPdf(
          _joinSourcePath(directRoot, relativePath),
          onProgress:
              (progress) => onProgress?.call(
                '$relativePath ${(progress * 100).round()}%',
              ),
        );
      } catch (error) {
        firstBookError ??= error;
        debugPrint('[LinkedLibraryFolder] Skipped unreadable PDF: $error');
        continue;
      }
      if (book == null) continue;
      await _collections.assignBooksToLibrary(
        bookIds: {book.id},
        targetLibraryId: libraryFor(relativePath),
      );
      added++;
    }

    for (final relativePath in _collect(root, (node) => node.archives)) {
      onProgress?.call(relativePath);
      Book? book;
      try {
        book =
            directRoot == null
                ? await _books.addSafLinkedArchive(
                  treeUri: folder.treeUri,
                  relativePath: relativePath,
                  onProgress:
                      (progress) => onProgress?.call(
                        '$relativePath ${(progress * 100).round()}%',
                      ),
                )
                : await _books.addExternalLinkedArchive(
                  sourcePath: _joinSourcePath(directRoot, relativePath),
                  onProgress:
                      (progress) => onProgress?.call(
                        '$relativePath ${(progress * 100).round()}%',
                      ),
                );
      } catch (error) {
        firstBookError ??= error;
        debugPrint('[LinkedLibraryFolder] Skipped unreadable archive: $error');
        continue;
      }
      if (book == null) continue;
      await _collections.assignBooksToLibrary(
        bookIds: {book.id},
        targetLibraryId: libraryFor(relativePath),
      );
      added++;
    }

    for (final relativePath in _collectImageFolders(root)) {
      onProgress?.call(relativePath);
      final title =
          relativePath.isEmpty
              ? folder.rootName
              : p.posix.basename(relativePath);
      Book? book;
      try {
        book =
            directRoot == null
                ? await _books.addSafImageFolder(
                  treeUri: folder.treeUri,
                  relativePath: relativePath,
                  title: title,
                  onProgress: onProgress,
                )
                : await _books.addExternalImageFolder(
                  sourcePath: _joinSourcePath(directRoot, relativePath),
                  title: title,
                  onProgress: onProgress,
                );
      } catch (error) {
        firstBookError ??= error;
        debugPrint(
          '[LinkedLibraryFolder] Skipped unreadable image folder: $error',
        );
        continue;
      }
      if (book == null) continue;
      await _collections.assignBooksToLibrary(
        bookIds: {book.id},
        targetLibraryId: libraryFor(relativePath),
      );
      added++;
    }
    if (added == 0 && firstBookError != null) {
      throw StateError('No books could be linked: $firstBookError');
    }
    return added;
  }

  String _joinSourcePath(String? rootPath, String relativePath) =>
      rootPath == null || relativePath.isEmpty
          ? relativePath
          : p.joinAll([rootPath, ...relativePath.split('/')]);

  Future<_LinkedFolderNode> _scanDirect(
    String rootPath,
    String relativePath, {
    void Function(String item)? onProgress,
  }) async {
    final currentPath =
        relativePath.isEmpty
            ? rootPath
            : p.joinAll([rootPath, ...relativePath.split('/')]);
    final node = _LinkedFolderNode(relativePath);
    onProgress?.call(relativePath.isEmpty ? rootPath : relativePath);
    var visitedEntries = 0;
    try {
      await for (final entity in Directory(
        currentPath,
      ).list(followLinks: false)) {
        final name = p.basename(entity.path);
        if (name.isEmpty || name.startsWith('.')) continue;
        final childPath =
            relativePath.isEmpty ? name : p.posix.join(relativePath, name);
        if (entity is Directory) {
          node.children.add(
            await _scanDirect(rootPath, childPath, onProgress: onProgress),
          );
        } else if (entity is File) {
          _addFile(node, name, childPath);
        }
        if (++visitedEntries % 64 == 0) onProgress?.call(childPath);
      }
    } on FileSystemException catch (error) {
      if (relativePath.isEmpty) rethrow;
      // Android can deny individual system-managed subfolders even when the
      // selected library root is readable. Keep books found in the rest of
      // the tree instead of aborting the whole registration.
      debugPrint(
        '[LinkedLibraryFolder] Skipped unreadable directory '
        '$currentPath: $error',
      );
    }
    node.finish();
    return node;
  }

  Future<_LinkedFolderNode> _scanSaf(
    String treeUri,
    String relativePath, {
    void Function(String item)? onProgress,
  }) async {
    final node = _LinkedFolderNode(relativePath);
    onProgress?.call(relativePath);
    final names = await AndroidSafService.listNamesInTreeDir(
      treeUri,
      relativePath: relativePath,
      throwOnError: true,
    );
    final files = await AndroidSafService.listFilesInTreeDir(
      treeUri,
      relativePath,
      throwOnError: true,
    );
    final fileNames = {for (final file in files) file.name};
    for (final file in files) {
      if (file.name.startsWith('.')) continue;
      final childPath =
          relativePath.isEmpty
              ? file.name
              : p.posix.join(relativePath, file.name);
      _addFile(node, file.name, childPath);
    }
    for (final name in names) {
      if (name.isEmpty ||
          name.startsWith('.') ||
          name == '.' ||
          name == '..' ||
          name.contains('/') ||
          fileNames.contains(name)) {
        continue;
      }
      final childPath =
          relativePath.isEmpty ? name : p.posix.join(relativePath, name);
      node.children.add(
        await _scanSaf(treeUri, childPath, onProgress: onProgress),
      );
    }
    node.finish();
    return node;
  }

  void _addFile(_LinkedFolderNode node, String name, String relativePath) {
    final extension = p.extension(name).toLowerCase();
    if (extension == '.epub' || extension == '.txt' ||
        kindleBookExtensions.contains(extension) ||
        audioBookExtensions.contains(extension)) {
      node.documents.add(relativePath);
    } else if (extension == '.pdf') {
      node.pdfs.add(relativePath);
    } else if (const {
      '.zip',
      '.cbz',
      '.rar',
      '.cbr',
      '.7z',
      '.cb7',
      '.lzh',
      '.lha',
    }.contains(extension)) {
      node.archives.add(relativePath);
    } else if (CbzParser.isImageFile(name)) {
      node.directImages = true;
    }
  }

  List<String> _collect(
    _LinkedFolderNode node,
    List<String> Function(_LinkedFolderNode) pick,
  ) => [
    ...pick(node),
    for (final child in node.children) ..._collect(child, pick),
  ];

  List<String> _collectImageFolders(_LinkedFolderNode node, {int depth = 0}) {
    if (node.directImages) return [node.relativePath];
    if (node.hasImages &&
        !node.hasDocuments &&
        !node.hasArchives &&
        depth >= 2) {
      return [node.relativePath];
    }
    return [
      for (final child in node.children)
        ..._collectImageFolders(child, depth: depth + 1),
    ];
  }

  void _watch(LinkedLibraryFolder folder, String path) {
    final key = folder.key;
    final existing = _watches[key];
    if (existing?.path == path) return;
    if (existing != null) unawaited(existing.cancel());
    try {
      final subscription = Directory(path)
          .watch(recursive: true)
          .listen(
            (_) => _scheduleRescan(key),
            onError: (Object error, StackTrace stackTrace) {
              debugPrint('[LinkedLibraryFolder] Watch failed: $error');
              unawaited(_stopWatching(key));
            },
            onDone: () => unawaited(_stopWatching(key)),
          );
      _watches[key] = _FolderWatch(path, subscription);
    } on FileSystemException catch (error) {
      debugPrint('[LinkedLibraryFolder] Cannot watch folder: $error');
    }
  }

  void _scheduleRescan(String treeUri) {
    final watch = _watches[treeUri];
    if (watch == null || _disposed) return;
    watch.debounce?.cancel();
    watch.debounce = Timer(const Duration(milliseconds: 900), () {
      unawaited(syncAll());
    });
  }

  Future<void> _stopWatching(String treeUri) async {
    final watch = _watches.remove(treeUri);
    if (watch != null) await watch.cancel();
  }

  Future<void> dispose() async {
    _disposed = true;
    final watches = _watches.values.toList();
    _watches.clear();
    await Future.wait(watches.map((watch) => watch.cancel()));
  }
}

class _LinkedFolderNode {
  _LinkedFolderNode(this.relativePath);

  final String relativePath;
  final List<String> documents = [];
  final List<String> pdfs = [];
  final List<String> archives = [];
  final List<_LinkedFolderNode> children = [];
  bool directImages = false;
  bool hasImages = false;
  bool hasDocuments = false;
  bool hasArchives = false;

  void finish() {
    hasImages = directImages || children.any((child) => child.hasImages);
    hasDocuments =
        documents.isNotEmpty ||
        pdfs.isNotEmpty ||
        children.any((child) => child.hasDocuments);
    hasArchives =
        archives.isNotEmpty || children.any((child) => child.hasArchives);
  }
}

class _FolderWatch {
  _FolderWatch(this.path, this.subscription);

  final String path;
  final StreamSubscription<FileSystemEvent> subscription;
  Timer? debounce;

  Future<void> cancel() async {
    debounce?.cancel();
    await subscription.cancel();
  }
}
