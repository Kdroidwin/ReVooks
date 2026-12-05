import 'package:local_manga_ocr/local_manga_ocr.dart';
import 'package:mekuru/features/manga/data/services/manga_cache_store.dart';
import 'package:mekuru/features/manga/data/services/ocr_background_worker.dart';

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:mekuru/core/platform/android_saf_service.dart';
import 'package:mekuru/core/platform/ios_storage.dart';
import 'package:mekuru/core/database/database_provider.dart';
import 'package:mekuru/core/utils/atomic_file.dart';
import 'package:mekuru/features/backup/data/models/full_backup_manifest.dart';
import 'package:mekuru/features/library/data/services/epub_manga_converter.dart';
import 'package:mekuru/features/library/data/services/saf_book_reference.dart';
import 'package:mekuru/features/library/data/services/epub_parser.dart';
import 'package:mekuru/features/library/data/services/audio_book_formats.dart';
import 'package:mekuru/features/library/data/services/lanczos3_resize.dart';
import 'package:mekuru/features/library/data/services/plain_text_epub.dart';
import 'package:mekuru/features/library/data/services/kindle_book_formats.dart';
import 'package:mekuru/features/manga/data/models/mokuro_models.dart';
import 'package:mekuru/features/manga/data/services/cbz_parser.dart';
import 'package:mekuru/features/manga/data/services/manga_cbz_export.dart';
import 'package:mekuru/features/manga/data/services/mokuro_parser.dart';
import 'package:mekuru/features/manga/data/services/mokuro_word_segmenter.dart';
import 'package:mekuru/features/manga/data/services/pdf_pages.dart';
import 'package:mekuru/features/manga/data/services/pdf_text_blocks.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

/// compute() entry point: (epubPath, extractDir) → parsed metadata.
Future<EpubMetadata> _parseEpubForImport((String, String) args) =>
    EpubParser.parseEpub(args.$1, args.$2);

/// Reads linked EPUB metadata off the UI isolate. The book and its cover stay
/// at their original path; covers are decoded on demand for the library grid.
Future<Map<String, Object?>> _readLinkedEpubMetadata(String sourcePath) async {
  final metadata = await EpubParser.parseMetadataOnly(sourcePath);
  return {
    'title': metadata.title,
    'coverImageRelativePath': metadata.coverImageRelativePath,
    'language': metadata.language,
    'pageProgressionDirection': metadata.pageProgressionDirection,
    'primaryWritingMode': metadata.primaryWritingMode,
    'hasVerticalCss': metadata.hasVerticalCss,
  };
}

Future<Uint8List?> _extractLinkedEpubCover((String, String) args) async {
  final bytes = await EpubParser.extractCoverImageBytes(args.$1, args.$2);
  return bytes == null ? null : Uint8List.fromList(bytes);
}

Future<List<String>> _listLinkedArchiveImages(String archivePath) =>
    CbzParser.listImageEntryPaths(archivePath);

Future<Uint8List?> _readLinkedArchiveCover((String, String) args) =>
    CbzParser.readImageEntryBytes(args.$1, args.$2);

/// Converts a source cover to a small cache image without blocking the UI.
/// The source book remains in its original folder.
Uint8List? _makeLinkedCoverThumbnail(Uint8List bytes) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) return null;
  final longestEdge = decoded.width > decoded.height
      ? decoded.width
      : decoded.height;
  final thumbnail = longestEdge > 512
      ? resizeLanczos3(
          decoded,
          width: (decoded.width * 512 / longestEdge).round().clamp(1, 512),
          height: (decoded.height * 512 / longestEdge).round().clamp(1, 512),
        )
      : decoded;
  return Uint8List.fromList(img.encodePng(thumbnail, level: 6));
}

/// compute() entry point: (cacheDir, outPath, title, rtl) → written page
/// count.
Future<int> _writeCbzForExport((String, String, String, bool) args) =>
    writeCbz(args.$1, args.$2, title: args.$3, rtl: args.$4);

/// A manga import found no page images.
class NoPagesException implements Exception {
  const NoPagesException();

  @override
  String toString() => 'No pages found.';
}

/// Repository for book CRUD operations and EPUB import.
class BookRepository {
  final AppDatabase _db;
  static const String originalMokuroOcrBackupFileName =
      'pages_cache.original_mokuro.json';
  static const _uuid = Uuid();

  BookRepository(this._db);

  /// Collision-proof directory name for an imported book: a sortable
  /// timestamp plus a random suffix, so concurrent or rapid imports (e.g.
  /// batch import) can never claim the same directory.
  @visibleForTesting
  static String uniqueImportDirName(String prefix) {
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final suffix = _uuid.v4().substring(0, 8);
    return '${prefix}_${timestamp}_$suffix';
  }

  /// Dir names currently being populated by an import. The orphan sweep must
  /// never touch these, regardless of any other signal — the name-timestamp
  /// age gate alone would miss an import that straddles a forward clock jump
  /// (e.g. an NTP sync), and must stay safe if [sweepOrphanImportDirs] is
  /// ever called with a smaller `minAge`.
  @visibleForTesting
  static final inFlightImportDirNames = <String>{};

  /// Matches every naming era of import dirs — `<prefix>_<ms>` with an
  /// optional `_<uuid8>` suffix (added later for batch-import collisions) —
  /// capturing the creation timestamp in group 1.
  @visibleForTesting
  static final importDirName = RegExp(
    r'^(?:book|manga)_(\d+)(?:_[0-9a-f]{8})?$',
  );

  /// True while any import is writing into `books/` (see
  /// [inFlightImportDirNames]); a full backup taken now would ship a
  /// half-written directory.
  static bool get hasImportInFlight =>
      inFlightImportDirNames.isNotEmpty || _pdfImportsPending > 0;

  /// PDF imports run one at a time. Each encodes a few pages in isolates, and
  /// the UI isolate can't run while the Dart VM's isolate slots (8 on a phone)
  /// are all encoding: three books added together froze the app (MEKURU-2P).
  static Future<void> _pdfImports = Future.value();
  static var _pdfImportsPending = 0;

  static const booksSegment = 'books';

  /// The single root every import dir lives under. Keep [booksSegment] and
  /// this helper the only spellings of the layout — [claimedDirNames] must
  /// always look for the same segment the writer creates.
  static Future<Directory> _booksRootDir() async {
    final appDir = await getApplicationSupportDirectory();
    return Directory(p.join(appDir.path, booksSegment));
  }

  /// Dir names under a `books` path segment that [path] claims — every
  /// occurrence, never the absolute prefix, because stored paths go stale
  /// when Android restores the app into a different data directory. Also
  /// how the full backup decides which directories ship.
  static Iterable<String> claimedDirNames(String path) sync* {
    final parts = p.split(p.normalize(path));
    for (var i = 0; i < parts.length - 1; i++) {
      if (parts[i] == booksSegment) yield parts[i + 1];
    }
  }

  // ──────────────── Queries ────────────────

  /// Get all books ordered by date added (newest first).
  Future<List<Book>> getAllBooks() => (_db.select(
    _db.books,
  )..orderBy([(t) => OrderingTerm.desc(t.dateAdded)])).get();

  /// Watch all books (reactive stream).
  Stream<List<Book>> watchAllBooks() => (_db.select(
    _db.books,
  )..orderBy([(t) => OrderingTerm.desc(t.dateAdded)])).watch();

  /// Get a single book by id.
  Future<Book?> getBookById(int id) =>
      (_db.select(_db.books)..where((t) => t.id.equals(id))).getSingleOrNull();

  /// Get the most recently read book (by [lastReadAt]).
  /// Returns `null` if no book has been opened yet.
  Future<Book?> getMostRecentlyReadBook() =>
      (_db.select(_db.books)
            ..where((t) => t.lastReadAt.isNotNull())
            ..orderBy([(t) => OrderingTerm.desc(t.lastReadAt)])
            ..limit(1))
          .getSingleOrNull();

  // ──────────────── Import ────────────────

  /// Creates a fresh import directory under app storage, runs [body] in it,
  /// and deletes the directory (recursive, best-effort) if [body] throws, so
  /// a failed import never strands a partial copy/extraction in app storage.
  Future<T> _inNewImportDir<T>(
    String prefix,
    Future<T> Function(Directory dir) body,
  ) async {
    final name = uniqueImportDirName(prefix);
    final dir = Directory(p.join((await _booksRootDir()).path, name));
    inFlightImportDirNames.add(name);
    try {
      await dir.create(recursive: true);
      // Books stay out of iCloud backups: they can be gigabytes, and the
      // app's own backup is the supported way to move a library.
      await excludeFromIosBackup([dir.parent.path]);
      return await body(dir);
    } catch (_) {
      try {
        await dir.delete(recursive: true);
      } catch (_) {
        // Best-effort only — the OS may still hold file locks (Windows).
      }
      rethrow;
    } finally {
      inFlightImportDirNames.remove(name);
    }
  }

  /// Stores only a downscaled cover preview for an externally linked book.
  /// The linked EPUB, PDF, or archive itself stays untouched in shared storage.
  Future<void> _storeLinkedCover(int bookId, Uint8List bytes) async {
    final thumbnail = await compute(_makeLinkedCoverThumbnail, bytes);
    if (thumbnail == null || thumbnail.isEmpty) return;
    final supportDirectory = await getApplicationSupportDirectory();
    final directory = Directory(
      p.join(supportDirectory.path, 'linked_covers', '$bookId'),
    );
    await directory.create(recursive: true);
    final coverPath = p.join(directory.path, 'source_cover.png');
    await writeBytesAtomic(File(coverPath), thumbnail);
    await (_db.update(_db.books)..where((book) => book.id.equals(bookId)))
        .write(BooksCompanion(coverImagePath: Value(coverPath)));
  }

  Future<void> _cacheLinkedEpubCoverIfMissing(
    Book book,
    String sourcePath,
  ) async {
    if (book.coverImagePath != null ||
        p.extension(sourcePath).toLowerCase() != '.epub') {
      return;
    }
    try {
      final metadata = await compute(_readLinkedEpubMetadata, sourcePath);
      final relativePath = metadata['coverImageRelativePath'] as String?;
      if (relativePath == null) return;
      final bytes = await compute(_extractLinkedEpubCover, (
        sourcePath,
        relativePath,
      ));
      if (bytes != null) await _storeLinkedCover(book.id, bytes);
    } catch (error) {
      debugPrint('[LinkedEPUB] Could not cache cover: $error');
    }
  }

  Future<void> _cacheSafLinkedEpubCoverIfMissing(
    Book book,
    String treeUri,
    String relativePath,
  ) async {
    if (book.coverImagePath != null) return;
    final uri = await AndroidSafService.getDocumentUriInTree(
      treeUri,
      relativePath,
    );
    if (uri == null) return;
    final temporary = await getTemporaryDirectory();
    final stagedEpub = File(
      p.join(
        temporary.path,
        'linked_epub_${DateTime.now().microsecondsSinceEpoch}.epub',
      ),
    );
    try {
      await AndroidSafService.copyUriToFile(uri, stagedEpub.path);
      final metadata = await compute(_readLinkedEpubMetadata, stagedEpub.path);
      final coverRelativePath = metadata['coverImageRelativePath'] as String?;
      if (coverRelativePath == null) return;
      final bytes = await compute(_extractLinkedEpubCover, (
        stagedEpub.path,
        coverRelativePath,
      ));
      if (bytes != null) await _storeLinkedCover(book.id, bytes);
    } catch (error) {
      debugPrint('[LinkedEPUB] Could not cache SAF cover: $error');
    } finally {
      try {
        await stagedEpub.delete();
      } catch (_) {
        // A failed stream may not have created its temporary file.
      }
    }
  }

  Future<void> _cacheLinkedKindleCoverIfMissing(
    Book book,
    String sourcePath,
  ) async {
    if (book.coverImagePath != null) return;
    try {
      final metadata = await readKindleMetadataFromFile(sourcePath);
      final bytes = metadata['coverBytes'] as Uint8List?;
      if (bytes != null) await _storeLinkedCover(book.id, bytes);
    } catch (error) {
      debugPrint('[LinkedKindle] Could not cache cover: $error');
    }
  }

  Future<void> _cacheSafLinkedKindleCoverIfMissing(
    Book book,
    String treeUri,
    String relativePath,
  ) async {
    if (book.coverImagePath != null) return;
    final uri = await AndroidSafService.getDocumentUriInTree(
      treeUri,
      relativePath,
    );
    if (uri == null) return;
    try {
      final size = await AndroidSafService.getDocumentSize(uri);
      if (size == null || size > kindleBookMaxBytes) return;
      final bytes = await AndroidSafService.readBytesFromUri(uri);
      if (bytes == null) return;
      final metadata = await readKindleMetadataFromBytes(bytes);
      final coverBytes = metadata['coverBytes'] as Uint8List?;
      if (coverBytes != null) await _storeLinkedCover(book.id, coverBytes);
    } catch (error) {
      debugPrint('[LinkedKindle] Could not cache SAF cover: $error');
    }
  }

  Future<void> _cacheLinkedArchiveCoverIfMissing(
    Book book,
    String sourcePath,
    MokuroBook cached,
  ) async {
    if (book.coverImagePath != null || cached.pages.isEmpty) return;
    try {
      final coverName = CbzParser.coverCandidates(
        cached.pages.map((page) => page.imageFileName),
      ).firstOrNull;
      if (coverName == null) return;
      final bytes = await compute(_readLinkedArchiveCover, (
        sourcePath,
        coverName,
      ));
      if (bytes != null) await _storeLinkedCover(book.id, bytes);
    } catch (error) {
      debugPrint('[LinkedArchive] Could not cache cover: $error');
    }
  }

  Future<void> _cacheLinkedPdfCoverIfMissing(
    Book book,
    String sourcePath,
  ) async {
    if (book.coverImagePath != null) return;
    try {
      final pdf = await PdfPages.open(sourcePath);
      try {
        if (pdf.pageCount == 0) return;
        await _storeLinkedCover(
          book.id,
          await pdf.renderBytes(0, widthPx: 512),
        );
      } finally {
        await pdf.close();
      }
    } catch (error) {
      debugPrint('[LinkedPDF] Could not cache cover: $error');
    }
  }

  /// Every manga import goes through here: one without pages would become
  /// an empty, unreadable book (MEKURU-1R).
  static void _requirePages(int pageCount) {
    if (pageCount == 0) throw const NoPagesException();
  }

  /// Import an EPUB file into the library.
  ///
  /// 1. Copies the EPUB to app storage
  /// 2. Unzips and parses metadata
  /// 3. Extracts cover image
  /// 4. Creates a Book entry in the database, with [sourceId] when it is a
  ///    downloaded free book ([Books.sourceId])
  ///
  /// Returns the created [Book].
  Future<Book> importEpub(String sourcePath, {String? sourceId}) async {
    // Reject over-cap files before the copy below — a rejected import must
    // not strand a full-size copy in app storage.
    await EpubParser.ensureWithinSizeCap(File(sourcePath));

    return _inNewImportDir('book', (bookDir) async {
      // Copy EPUB to app storage
      final epubFileName = p.basename(sourcePath);
      final storedEpubPath = p.join(bookDir.path, epubFileName);
      await File(sourcePath).copy(storedEpubPath);

      // Unzip to a subdirectory
      final extractDir = p.join(bookDir.path, 'content');
      await Directory(extractDir).create(recursive: true);

      // Parse EPUB metadata — extraction inflates up to the whole book, so
      // keep it off the UI isolate.
      final metadata = await compute(_parseEpubForImport, (
        storedEpubPath,
        extractDir,
      ));

      // Resolve cover image path
      String? coverImagePath;
      if (metadata.coverImageRelativePath != null) {
        final coverPath = p.join(extractDir, metadata.coverImageRelativePath!);
        if (await File(coverPath).exists()) {
          coverImagePath = coverPath;
        }
      }

      // Insert into database
      final bookId = await _db
          .into(_db.books)
          .insert(
            BooksCompanion.insert(
              title: metadata.title,
              filePath: extractDir,
              coverImagePath: coverImagePath != null
                  ? Value(coverImagePath)
                  : const Value.absent(),
              language: metadata.language != null
                  ? Value(metadata.language)
                  : const Value.absent(),
              pageProgressionDirection:
                  metadata.pageProgressionDirection != null
                  ? Value(metadata.pageProgressionDirection)
                  : const Value.absent(),
              primaryWritingMode: metadata.primaryWritingMode != null
                  ? Value(metadata.primaryWritingMode)
                  : const Value.absent(),
              hasVerticalCss: Value(metadata.hasVerticalCss),
              sourceId: Value.absentIfNull(sourceId),
            ),
          );

      return (await getBookById(bookId))!;
    });
  }

  /// Adds a web novel as a small metadata record. Novel text is fetched and
  /// cached one chapter at a time when the user opens it; the source work is
  /// never bulk-downloaded or copied into the library.
  Future<Book> addNativeNovel({
    required String site,
    required String workId,
    required String title,
    required String author,
    required String story,
    required String sourceUrl,
    int? episodeCount,
  }) async {
    if (!const {'narou', 'kakuyomu'}.contains(site) ||
        !RegExp(r'^[a-zA-Z0-9_-]{1,64}$').hasMatch(workId)) {
      throw ArgumentError('Invalid novel site or work id.');
    }
    final sourceId = 'novel:$site:$workId';
    final existing = await (_db.select(
      _db.books,
    )..where((book) => book.sourceId.equals(sourceId))).getSingleOrNull();
    if (existing != null) return existing;

    return _inNewImportDir('book', (bookDir) async {
      final manifestPath = p.join(bookDir.path, 'novel.json');
      final manifest = <String, Object?>{
        'version': 1,
        'site': site,
        'workId': workId,
        'title': title,
        'author': author,
        'story': story,
        'sourceUrl': sourceUrl,
        'episodeCount': episodeCount,
        'episodes': const <Object?>[],
      };
      await writeBytesAtomic(
        File(manifestPath),
        utf8.encode(jsonEncode(manifest)),
      );
      final id = await _db
          .into(_db.books)
          .insert(
            BooksCompanion.insert(
              title: title,
              filePath: manifestPath,
              bookType: const Value('native_novel'),
              sourceId: Value(sourceId),
              language: const Value('ja'),
              totalPages: Value(episodeCount ?? 0),
            ),
          );
      return (await getBookById(id))!;
    });
  }

  /// Converts a picked plain-text file into a small EPUB in the app library,
  /// so it uses the same reader, progress, bookmarks and text settings.
  Future<Book> importText(String sourcePath) async {
    final title = p.basenameWithoutExtension(sourcePath);
    final bytes = await File(sourcePath).readAsBytes();
    final epubBytes = buildPlainTextEpub(title: title, sourceBytes: bytes);

    return _inNewImportDir('book', (bookDir) async {
      final storedEpub = File(p.join(bookDir.path, 'book.epub'));
      await storedEpub.writeAsBytes(epubBytes, flush: true);
      final contentDir = Directory(p.join(bookDir.path, 'content'));
      await contentDir.create(recursive: true);
      final bookId = await _db
          .into(_db.books)
          .insert(
            BooksCompanion.insert(title: title, filePath: contentDir.path),
          );
      return (await getBookById(bookId))!;
    });
  }

  /// Adds an EPUB, TXT, or MOBI-derived Kindle file from Android SAF as a live
  /// reference. The source file remains in its selected folder. TXT and Kindle
  /// files are converted to temporary EPUBs only while opening the reader.
  Future<Book?> addSafLinkedBook({
    required String treeUri,
    required String relativePath,
  }) async {
    final normalizedPath = _normalizeSafRelativePath(relativePath);
    final storedPath = SafBookReference(
      treeUri: treeUri,
      relativePath: normalizedPath,
    ).encode();
    final existing = await (_db.select(
      _db.books,
    )..where((t) => t.filePath.equals(storedPath))).getSingleOrNull();
    if (existing != null) {
      if (existing.coverImagePath == null) {
        final extension = p.posix.extension(normalizedPath).toLowerCase();
        if (extension == '.epub') {
          await _cacheSafLinkedEpubCoverIfMissing(
            existing,
            treeUri,
            normalizedPath,
          );
        } else if (kindleBookExtensions.contains(extension)) {
          await _cacheSafLinkedKindleCoverIfMissing(
            existing,
            treeUri,
            normalizedPath,
          );
        }
      }
      return null;
    }

    Map<String, Object?>? epubMetadata;
    Map<String, Object?>? kindleMetadata;
    Uint8List? coverBytes;
    final extension = p.posix.extension(normalizedPath).toLowerCase();
    if (extension == '.epub') {
      final uri = await AndroidSafService.getDocumentUriInTree(
        treeUri,
        normalizedPath,
      );
      if (uri != null) {
        final temporary = await getTemporaryDirectory();
        final stagedEpub = File(
          p.join(
            temporary.path,
            'linked_epub_${DateTime.now().microsecondsSinceEpoch}.epub',
          ),
        );
        try {
          await AndroidSafService.copyUriToFile(uri, stagedEpub.path);
          epubMetadata = await compute(
            _readLinkedEpubMetadata,
            stagedEpub.path,
          );
          final coverRelativePath =
              epubMetadata?['coverImageRelativePath'] as String?;
          if (coverRelativePath != null) {
            coverBytes = await compute(_extractLinkedEpubCover, (
              stagedEpub.path,
              coverRelativePath,
            ));
          }
        } catch (error) {
          debugPrint('[LinkedEPUB] Could not read SAF metadata: $error');
        } finally {
          try {
            await stagedEpub.delete();
          } catch (_) {
            // A failed stream may not have created its temporary file.
          }
        }
      }
    } else if (kindleBookExtensions.contains(extension)) {
      final uri = await AndroidSafService.getDocumentUriInTree(
        treeUri,
        normalizedPath,
      );
      if (uri != null) {
        try {
          final size = await AndroidSafService.getDocumentSize(uri);
          if (size != null && size <= kindleBookMaxBytes) {
            final bytes = await AndroidSafService.readBytesFromUri(uri);
            if (bytes != null) {
              kindleMetadata = await readKindleMetadataFromBytes(bytes);
              coverBytes = kindleMetadata['coverBytes'] as Uint8List?;
            }
          }
        } catch (error) {
          debugPrint('[LinkedKindle] Could not read SAF metadata: $error');
        }
      }
    }
    final title =
        (epubMetadata?['title'] as String?) ??
        (kindleMetadata?['title'] as String?) ??
        p.posix.basenameWithoutExtension(normalizedPath);
    final id = await _db
        .into(_db.books)
        .insert(
          BooksCompanion.insert(
            title: title,
            filePath: storedPath,
            language: Value(epubMetadata?['language'] as String?),
            pageProgressionDirection: Value(
              epubMetadata?['pageProgressionDirection'] as String?,
            ),
            primaryWritingMode: Value(
              epubMetadata?['primaryWritingMode'] as String?,
            ),
            hasVerticalCss: Value(epubMetadata?['hasVerticalCss'] as bool?),
          ),
        );
    var book = (await getBookById(id))!;
    if (coverBytes != null) {
      await _storeLinkedCover(id, coverBytes);
      book = (await getBookById(id))!;
    }
    return book;
  }

  Future<Book?> addExternalLinkedBook(String sourcePath) async {
    final normalizedPath = File(sourcePath).absolute.path;
    final extension = p.extension(normalizedPath).toLowerCase();
    if (extension != '.epub' &&
        extension != '.txt' &&
        !kindleBookExtensions.contains(extension)) {
      return null;
    }
    if (!await File(normalizedPath).exists()) return null;
    final storedPath = ExternalBookReference(path: normalizedPath).encode();
    final existing = await (_db.select(
      _db.books,
    )..where((t) => t.filePath.equals(storedPath))).getSingleOrNull();
    if (existing != null) {
      if (kindleBookExtensions.contains(extension)) {
        await _cacheLinkedKindleCoverIfMissing(existing, normalizedPath);
      } else {
        await _cacheLinkedEpubCoverIfMissing(existing, normalizedPath);
      }
      return null;
    }
    Map<String, Object?>? epubMetadata;
    Map<String, Object?>? kindleMetadata;
    Uint8List? coverBytes;
    if (extension == '.epub') {
      try {
        epubMetadata = await compute(_readLinkedEpubMetadata, normalizedPath);
        final coverRelativePath =
            epubMetadata?['coverImageRelativePath'] as String?;
        if (coverRelativePath != null) {
          coverBytes = await compute(_extractLinkedEpubCover, (
            normalizedPath,
            coverRelativePath,
          ));
        }
      } catch (error) {
        debugPrint('[LinkedEPUB] Could not read metadata: $error');
      }
    } else if (kindleBookExtensions.contains(extension)) {
      try {
        kindleMetadata = await readKindleMetadataFromFile(normalizedPath);
        coverBytes = kindleMetadata['coverBytes'] as Uint8List?;
      } catch (error) {
        debugPrint('[LinkedKindle] Could not read metadata: $error');
      }
    }
    final title =
        (epubMetadata?['title'] as String?) ??
        (kindleMetadata?['title'] as String?) ??
        p.basenameWithoutExtension(normalizedPath);
    final id = await _db
        .into(_db.books)
        .insert(
          BooksCompanion.insert(
            title: title,
            filePath: storedPath,
            language: Value(epubMetadata?['language'] as String?),
            pageProgressionDirection: Value(
              epubMetadata?['pageProgressionDirection'] as String?,
            ),
            primaryWritingMode: Value(
              epubMetadata?['primaryWritingMode'] as String?,
            ),
            hasVerticalCss: Value(epubMetadata?['hasVerticalCss'] as bool?),
          ),
        );
    var book = (await getBookById(id))!;
    if (coverBytes != null) {
      await _storeLinkedCover(id, coverBytes);
      book = (await getBookById(id))!;
    }
    return book;
  }

  /// Adds an audiobook source without copying its media into app storage.
  /// Android document-picker URIs keep their persisted SAF grant; ordinary
  /// filesystem paths use the same external reference format as linked EPUBs.
  Future<Book?> addExternalLinkedAudioBook(
    String sourcePath, {
    String? title,
    bool returnExisting = false,
  }) async {
    final isContentUri = AndroidSafService.isContentUri(sourcePath);
    final normalizedPath = isContentUri
        ? sourcePath
        : File(sourcePath).absolute.path;
    final extension = p.extension(
      isContentUri ? Uri.parse(sourcePath).path : normalizedPath,
    ).toLowerCase();
    if (!audioBookExtensions.contains(extension)) return null;
    if (!isContentUri && !await File(normalizedPath).exists()) return null;
    final storedPath = isContentUri
        ? normalizedPath
        : ExternalBookReference(path: normalizedPath).encode();
    final existing = await (_db.select(
      _db.books,
    )..where((book) => book.filePath.equals(storedPath))).getSingleOrNull();
    if (existing != null) return returnExisting ? existing : null;
    final bookTitle = title?.trim().isNotEmpty == true
        ? title!.trim()
        : p.basenameWithoutExtension(
            isContentUri ? Uri.parse(sourcePath).path : normalizedPath,
          );
    final id = await _db
        .into(_db.books)
        .insert(
          BooksCompanion.insert(
            title: bookTitle,
            filePath: storedPath,
            bookType: const Value('audio'),
          ),
        );
    return getBookById(id);
  }

  /// Adds an audiobook inside a linked SAF folder, retaining the folder
  /// permission and keeping the large source file in its original location.
  Future<Book?> addSafLinkedAudioBook({
    required String treeUri,
    required String relativePath,
  }) async {
    final normalizedPath = _normalizeSafRelativePath(relativePath);
    if (!audioBookExtensions.contains(
      p.posix.extension(normalizedPath).toLowerCase(),
    )) {
      return null;
    }
    final storedPath = SafBookReference(
      treeUri: treeUri,
      relativePath: normalizedPath,
    ).encode();
    final existing = await (_db.select(
      _db.books,
    )..where((book) => book.filePath.equals(storedPath))).getSingleOrNull();
    if (existing != null) return null;
    final id = await _db
        .into(_db.books)
        .insert(
          BooksCompanion.insert(
            title: p.posix.basenameWithoutExtension(normalizedPath),
            filePath: storedPath,
            bookType: const Value('audio'),
          ),
        );
    return getBookById(id);
  }

  /// Adds a SAF-backed image folder as one manga book. Page metadata stays in
  /// app storage, while page images continue to be read from the user's
  /// selected folder through SAF.
  Future<Book?> addSafImageFolder({
    required String treeUri,
    required String relativePath,
    required String title,
    void Function(String relativeFile)? onProgress,
  }) async {
    final normalizedPath = _normalizeSafRelativePath(relativePath);
    if (await _hasSafImageFolder(treeUri, normalizedPath)) return null;
    final imagePaths = await _listSafImagePaths(
      treeUri,
      normalizedPath,
      basePath: normalizedPath,
      onProgress: onProgress,
    );
    if (imagePaths.isEmpty) return null;
    imagePaths.sort(CbzParser.compareNaturalPaths);

    final pages = [
      for (var i = 0; i < imagePaths.length; i++)
        MokuroPage(
          pageIndex: i,
          imageFileName: imagePaths[i],
          imgWidth: 0,
          imgHeight: 0,
          blocks: const [],
          ocr: const {'completed': false},
        ),
    ];
    String? coverUri;
    final coverPath = CbzParser.coverCandidates(imagePaths).firstOrNull;
    if (coverPath != null) {
      final relativeCover = normalizedPath.isEmpty
          ? coverPath
          : p.posix.join(normalizedPath, coverPath);
      coverUri = await AndroidSafService.getDocumentUriInTree(
        treeUri,
        relativeCover,
      );
    }

    return _inNewImportDir('manga', (cacheDir) async {
      final mokuroBook = MokuroBook(
        title: title,
        imageDirPath: 'saf-linked://$treeUri/$normalizedPath',
        safTreeUri: treeUri,
        safImageDirRelativePath: normalizedPath,
        pages: pages,
      );
      return _saveMangaBook(cacheDir, mokuroBook, coverImagePath: coverUri);
    });
  }

  Future<Book?> addExternalImageFolder({
    required String sourcePath,
    required String title,
    void Function(String relativeFile)? onProgress,
  }) async {
    final directory = Directory(sourcePath).absolute;
    if (!await directory.exists()) return null;
    final canonicalPath = directory.resolveSymbolicLinksSync();
    for (final book in await getAllBooks()) {
      if (book.bookType != 'manga') continue;
      try {
        final cached = await MangaCacheStore.read(
          p.join(book.filePath, mangaPagesCacheFileName),
        );
        if (cached.safTreeUri == null && cached.imageDirPath == canonicalPath) {
          return null;
        }
      } catch (_) {
        // A damaged cache cannot claim this directory.
      }
    }

    final images = <(String path, String relative)>[];
    await for (final entity in Directory(
      canonicalPath,
    ).list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final relative = p
          .relative(entity.path, from: canonicalPath)
          .replaceAll('\\', '/');
      if (relative.split('/').any((segment) => segment.startsWith('.')) ||
          !CbzParser.isImageFile(relative)) {
        continue;
      }
      images.add((entity.path, relative));
      onProgress?.call(relative);
    }
    images.sort((a, b) => CbzParser.compareNaturalPaths(a.$2, b.$2));
    if (images.isEmpty) return null;

    final pages = <MokuroPage>[];
    for (var i = 0; i < images.length; i++) {
      final relative = images[i].$2;
      pages.add(
        MokuroPage(
          pageIndex: i,
          imageFileName: relative,
          // Read linked page dimensions when the page is opened. Probing
          // every image here made linking large folders perform one file
          // open per page before creating the library row.
          imgWidth: 0,
          imgHeight: 0,
          blocks: const [],
          ocr: const {'completed': false},
        ),
      );
    }
    final coverPath = CbzParser.coverCandidates(
      images.map((image) => image.$2),
    ).firstOrNull;

    return _inNewImportDir('manga', (cacheDir) async {
      final manga = MokuroBook(
        title: title,
        imageDirPath: canonicalPath,
        pages: pages,
      );
      return _saveMangaBook(
        cacheDir,
        manga,
        coverImagePath: coverPath == null
            ? null
            : p.join(canonicalPath, coverPath),
      );
    });
  }

  /// Registers a ZIP/CBZ/RAR/CBR as a SAF-backed manga book. Only its page
  /// index is persisted; the original archive is copied to a temporary
  /// directory for indexing and later staged/extracted to cache while open.
  Future<Book?> addSafLinkedArchive({
    required String treeUri,
    required String relativePath,
    void Function(double progress)? onProgress,
  }) async {
    final normalizedPath = _normalizeSafRelativePath(relativePath);
    final existing = await _findSafLinkedArchive(treeUri, normalizedPath);
    if (existing != null) {
      await _cacheSafLinkedArchiveCoverIfMissing(
        existing,
        treeUri,
        normalizedPath,
      );
      return null;
    }
    final uri = await AndroidSafService.getDocumentUriInTree(
      treeUri,
      normalizedPath,
    );
    if (uri == null) {
      throw FileSystemException(
        'The linked archive is no longer available.',
        normalizedPath,
      );
    }

    final temporary = await getTemporaryDirectory();
    final stagingDir = Directory(
      p.join(
        temporary.path,
        'saf_archive_index_${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    await stagingDir.create(recursive: true);
    final stagedArchive = File(
      p.join(stagingDir.path, p.posix.basename(normalizedPath)),
    );
    try {
      await AndroidSafService.copyUriToFile(uri, stagedArchive.path);
      onProgress?.call(0);
      final imagePaths = await compute(
        _listLinkedArchiveImages,
        stagedArchive.path,
      );
      onProgress?.call(1);
      if (imagePaths.isEmpty) return null;
      final coverName = CbzParser.coverCandidates(imagePaths).firstOrNull;
      final coverBytes = coverName == null
          ? null
          : await compute(_readLinkedArchiveCover, (
              stagedArchive.path,
              coverName,
            ));
      final title = p.posix.basenameWithoutExtension(normalizedPath);
      final pages = [
        for (var i = 0; i < imagePaths.length; i++)
          MokuroPage(
            pageIndex: i,
            imageFileName: imagePaths[i],
            imgWidth: 0,
            imgHeight: 0,
            blocks: const [],
            ocr: const {'completed': false},
          ),
      ];
      return await _inNewImportDir('manga', (cacheDir) async {
        final linkedBook = MokuroBook(
          title: title,
          imageDirPath: 'saf-archive://$treeUri/$normalizedPath',
          safTreeUri: treeUri,
          safArchiveRelativePath: normalizedPath,
          pages: pages,
        );
        final book = await _saveMangaBook(cacheDir, linkedBook);
        if (coverBytes != null) {
          await _storeLinkedCover(book.id, coverBytes);
          return (await getBookById(book.id))!;
        }
        return book;
      });
    } finally {
      try {
        await stagingDir.delete(recursive: true);
      } catch (_) {
        // The staging archive is disposable and never replaces the source.
      }
    }
  }

  Future<Book?> addExternalLinkedArchive({
    required String sourcePath,
    void Function(double progress)? onProgress,
  }) async {
    final canonicalPath = File(sourcePath).resolveSymbolicLinksSync();
    for (final book in await getAllBooks()) {
      if (book.bookType != 'manga') continue;
      try {
        final cached = await MangaCacheStore.read(
          p.join(book.filePath, mangaPagesCacheFileName),
        );
        if (cached.linkedArchiveFilePath == canonicalPath) {
          await _cacheLinkedArchiveCoverIfMissing(book, canonicalPath, cached);
          return null;
        }
      } catch (_) {
        // A damaged cache cannot claim this archive.
      }
    }
    onProgress?.call(0);
    final imagePaths = await compute(_listLinkedArchiveImages, canonicalPath);
    onProgress?.call(1);
    if (imagePaths.isEmpty) return null;
    final coverName = CbzParser.coverCandidates(imagePaths).firstOrNull;
    final coverBytes = coverName == null
        ? null
        : await compute(_readLinkedArchiveCover, (canonicalPath, coverName));
    final pages = [
      for (var i = 0; i < imagePaths.length; i++)
        MokuroPage(
          pageIndex: i,
          imageFileName: imagePaths[i],
          imgWidth: 0,
          imgHeight: 0,
          blocks: const [],
          ocr: const {'completed': false},
        ),
    ];
    return _inNewImportDir('manga', (cacheDir) async {
      final book = MokuroBook(
        title: p.basenameWithoutExtension(canonicalPath),
        imageDirPath: 'linked-archive://$canonicalPath',
        linkedArchiveFilePath: canonicalPath,
        pages: pages,
      );
      final saved = await _saveMangaBook(cacheDir, book);
      if (coverBytes != null) {
        await _storeLinkedCover(saved.id, coverBytes);
        return (await getBookById(saved.id))!;
      }
      return saved;
    });
  }

  Future<Book?> _findSafLinkedArchive(
    String treeUri,
    String relativePath,
  ) async {
    for (final book in await getAllBooks()) {
      if (book.bookType != 'manga') continue;
      try {
        final cached = await MangaCacheStore.read(
          p.join(book.filePath, mangaPagesCacheFileName),
        );
        if (cached.safTreeUri == treeUri &&
            cached.safArchiveRelativePath == relativePath) {
          return book;
        }
      } catch (_) {
        // A damaged or missing cache cannot claim this archive.
      }
    }
    return null;
  }

  Future<void> _cacheSafLinkedArchiveCoverIfMissing(
    Book book,
    String treeUri,
    String relativePath,
  ) async {
    if (book.coverImagePath != null) return;
    final uri = await AndroidSafService.getDocumentUriInTree(
      treeUri,
      relativePath,
    );
    if (uri == null) return;
    final temporary = await getTemporaryDirectory();
    final stagingDir = Directory(
      p.join(
        temporary.path,
        'saf_archive_cover_${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    await stagingDir.create(recursive: true);
    final stagedArchive = File(
      p.join(stagingDir.path, p.posix.basename(relativePath)),
    );
    try {
      await AndroidSafService.copyUriToFile(uri, stagedArchive.path);
      final cached = await MangaCacheStore.read(
        p.join(book.filePath, mangaPagesCacheFileName),
      );
      final coverName = CbzParser.coverCandidates(
        cached.pages.map((page) => page.imageFileName),
      ).firstOrNull;
      if (coverName == null) return;
      final bytes = await compute(_readLinkedArchiveCover, (
        stagedArchive.path,
        coverName,
      ));
      if (bytes != null) await _storeLinkedCover(book.id, bytes);
    } catch (error) {
      debugPrint('[LinkedArchive] Could not cache SAF cover: $error');
    } finally {
      try {
        await stagingDir.delete(recursive: true);
      } catch (_) {
        // This temporary copy is disposable; the source stays in SAF.
      }
    }
  }

  String _normalizeSafRelativePath(String relativePath) {
    final normalized = p.posix.normalize(relativePath.replaceAll('\\', '/'));
    if (normalized == '.' || normalized.isEmpty) return '';
    if (normalized.startsWith('/') ||
        normalized == '..' ||
        normalized.startsWith('../')) {
      throw ArgumentError.value(relativePath, 'relativePath');
    }
    return normalized;
  }

  Future<bool> _hasSafImageFolder(String treeUri, String relativePath) async {
    for (final book in await getAllBooks()) {
      if (book.bookType != 'manga') continue;
      try {
        final cached = await MangaCacheStore.read(
          p.join(book.filePath, mangaPagesCacheFileName),
        );
        if (cached.safTreeUri == treeUri &&
            cached.safImageDirRelativePath == relativePath) {
          return true;
        }
      } catch (_) {
        // A damaged or missing cache cannot claim this source folder.
      }
    }
    return false;
  }

  Future<List<String>> _listSafImagePaths(
    String treeUri,
    String relativePath, {
    required String basePath,
    void Function(String relativeFile)? onProgress,
  }) async {
    final result = <String>[];
    final names = await AndroidSafService.listNamesInTreeDir(
      treeUri,
      relativePath: relativePath,
    );
    final files = await AndroidSafService.listFilesInTreeDir(
      treeUri,
      relativePath,
    );
    final filesByName = {for (final file in files) file.name: file};
    for (final file in files) {
      if (file.name.startsWith('.') || !CbzParser.isImageFile(file.name)) {
        continue;
      }
      final treePath = relativePath.isEmpty
          ? file.name
          : p.posix.join(relativePath, file.name);
      final imagePath = basePath.isEmpty
          ? treePath
          : p.posix.relative(treePath, from: basePath);
      result.add(imagePath);
      onProgress?.call(treePath);
    }
    for (final name in names) {
      if (name.startsWith('.') ||
          filesByName.containsKey(name) ||
          name.isEmpty ||
          name == '.' ||
          name == '..' ||
          name.contains('/')) {
        continue;
      }
      final childPath = relativePath.isEmpty
          ? name
          : p.posix.join(relativePath, name);
      result.addAll(
        await _listSafImagePaths(
          treeUri,
          childPath,
          basePath: basePath,
          onProgress: onProgress,
        ),
      );
    }
    return result;
  }

  /// Import a manga book from a `.mokuro` or `.html` file.
  ///
  /// [filePath] is the file's location, which the image directory is found
  /// from. A manifest in an Android folder grant is read through
  /// [safTreeUri] and [safSelectedFileRelativePath] instead.
  ///
  /// Returns the created [Book].
  Future<Book> importMangaFromFile(
    String filePath, {
    String? safTreeUri,
    String? safSelectedFileRelativePath,
  }) async {
    debugPrint('[MangaImport] importMangaFromFile called with: $filePath');
    if (safTreeUri != null) {
      debugPrint(
        '[MangaImport] SAF enabled tree=$safTreeUri '
        'fileRel=$safSelectedFileRelativePath',
      );
    }

    final ext = p.extension(filePath).toLowerCase();
    // For folder-first SAF imports, copy only the selected .mokuro/.html file
    // to a temp file so the parser can read it locally while images/OCR stay
    // in place.
    var readPath = filePath;
    String? tempReadPath;

    if (safTreeUri != null && safSelectedFileRelativePath != null) {
      AndroidSafFailure? readFailure;
      final bytes = await AndroidSafService.readBytesFromTreePath(
        safTreeUri,
        safSelectedFileRelativePath,
        onFailure: (failure) => readFailure = failure,
      );
      if (bytes == null) {
        throw Exception(
          'Could not read selected file from folder access grant:\n'
          '$safSelectedFileRelativePath'
          '${readFailure == null ? '' : '\n$readFailure'}',
        );
      }

      final tmpDir = await getTemporaryDirectory();
      final tmpName =
          'manga_import_${DateTime.now().microsecondsSinceEpoch}$ext';
      tempReadPath = p.join(tmpDir.path, tmpName);
      await File(tempReadPath).writeAsBytes(bytes, flush: true);
      readPath = tempReadPath;
    }

    final (MokuroBookManifest, List<MokuroPage>) parsed;
    try {
      if (ext == '.mokuro') {
        parsed = await MokuroParser.parseMokuroFile(
          readPath,
          safTreeUri: safTreeUri,
          safSelectedFileRelativePath: safSelectedFileRelativePath,
        );
      } else if (ext == '.html') {
        parsed = await MokuroParser.parseSingleHtmlFile(
          readPath,
          safTreeUri: safTreeUri,
          safSelectedFileRelativePath: safSelectedFileRelativePath,
        );
      } else {
        throw UnsupportedError(
          'Unsupported file type: $ext\n'
          'Expected a .mokuro or .html file.',
        );
      }

      return await _importManifestWithPages(parsed.$1, parsed.$2);
    } finally {
      if (tempReadPath != null) {
        try {
          final tmp = File(tempReadPath);
          if (await tmp.exists()) {
            await tmp.delete();
          }
        } catch (_) {
          // Best-effort temp cleanup only.
        }
      }
    }
  }

  /// Import a manga archive (CBZ/ZIP or CBR/RAR, told apart by
  /// [CbzParser.extract]) into the library.
  ///
  /// Extracts images from the archive, reads dimensions for each page,
  /// and creates a manga book. When the archive embeds a `.mokuro` OCR
  /// manifest (e.g. one of our own exports, or images zipped together with
  /// mokuro output), its text blocks are imported so tap-to-lookup works
  /// immediately; otherwise pages get empty blocks and OCR can be run later.
  ///
  /// A ComicInfo.xml in the archive gives the book its title, its reading
  /// direction and its double pages. [title], when given, wins: server
  /// downloads keep the server's title, which re-linking matches.
  ///
  /// Returns the created [Book]. [hasOcr] is true when the manifest's OCR
  /// data was imported with it.
  Future<({Book book, bool hasOcr})> importCbz(
    String sourcePath, {
    String? title,
    void Function(double progress)? onProgress,
  }) async {
    return _inNewImportDir('manga', (cacheDir) async {
      // Extract the archive, which also reports each page's dimensions from
      // the bytes it already holds — no second pass over the extracted files.
      final cbzMeta = await CbzParser.extract(
        sourcePath,
        cacheDir.path,
        onProgress: onProgress,
      );

      // An embedded .mokuro manifest carries OCR data: pair its pages with
      // the extracted images so tap-to-lookup works without re-running OCR.
      // Any mismatch or parse failure falls back to the plain no-OCR import.
      final fileNames = cbzMeta.imageFileNames;
      final ocrPages = cbzMeta.mokuroJsonPath != null
          ? await pagesFromEmbeddedMokuro(cbzMeta)
          : null;

      final pages =
          ocrPages ??
          <MokuroPage>[
            for (var i = 0; i < fileNames.length; i++)
              MokuroPage(
                pageIndex: i,
                imageFileName: fileNames[i],
                imgWidth: cbzMeta.dimensionsOf(fileNames[i])?.width ?? 0,
                imgHeight: cbzMeta.dimensionsOf(fileNames[i])?.height ?? 0,
                blocks: const [],
              ),
          ];
      _requirePages(pages.length);

      // ComicInfo numbers pages in file order; a .mokuro may order them
      // otherwise, so the double pages are found by name.
      final comicInfo = cbzMeta.comicInfo;
      final doublePages = {
        for (final image in comicInfo?.doublePages ?? const <int>{})
          if (image < fileNames.length) fileNames[image],
      };

      final book = await _saveMangaBook(
        cacheDir,
        MokuroBook(
          title: title ?? comicInfo?.title ?? cbzMeta.title,
          imageDirPath: cbzMeta.imageDirPath,
          ocrSource: ocrPages != null ? 'mokuro' : null,
          ocrCompleted:
              ocrPages != null &&
              ocrPages.every((page) => page.ocr?['completed'] != false),
          pages: [
            for (final page in pages)
              doublePages.contains(page.imageFileName)
                  ? page.copyWith(spread: MangaPageSpread.center)
                  : page,
          ],
        ),
        coverImagePath: cbzMeta.coverImagePath,
        pageProgressionDirection: comicInfo?.direction,
      );
      return (book: book, hasOcr: ocrPages != null);
    });
  }

  /// Imports a directory of page images as one manga book, with the same
  /// storage layout and page metadata as an archive import.
  Future<({Book book, bool hasOcr})> importMangaFolder(
    String sourceDirPath, {
    void Function(double progress)? onProgress,
  }) async {
    return _inNewImportDir('manga', (cacheDir) async {
      final folderMeta = await CbzParser.extractFolder(
        sourceDirPath,
        cacheDir.path,
        onProgress: onProgress,
      );
      final fileNames = folderMeta.imageFileNames;
      final ocrPages = folderMeta.mokuroJsonPath == null
          ? null
          : await pagesFromEmbeddedMokuro(folderMeta);
      final pages =
          ocrPages ??
          <MokuroPage>[
            for (var i = 0; i < fileNames.length; i++)
              MokuroPage(
                pageIndex: i,
                imageFileName: fileNames[i],
                imgWidth: folderMeta.dimensionsOf(fileNames[i])?.width ?? 0,
                imgHeight: folderMeta.dimensionsOf(fileNames[i])?.height ?? 0,
                blocks: const [],
              ),
          ];
      _requirePages(pages.length);

      final book = await _saveMangaBook(
        cacheDir,
        MokuroBook(
          title: folderMeta.title,
          imageDirPath: folderMeta.imageDirPath,
          ocrSource: ocrPages != null ? 'mokuro' : null,
          ocrCompleted:
              ocrPages != null &&
              ocrPages.every((page) => page.ocr?['completed'] != false),
          pages: pages,
        ),
        coverImagePath: folderMeta.coverImagePath,
      );
      return (book: book, hasOcr: ocrPages != null);
    });
  }

  /// Imports a PDF as a manga-type book: one JPEG per page, with the PDF's
  /// own text laid out as tappable blocks, so text PDFs need no OCR. Pages
  /// without text (scanned) stay open to OCR. [title] defaults to the file
  /// name, like CBZ (servers name downloads after their title, which their
  /// re-linking matches). The caller keeps [sourcePath]; only page images
  /// are stored. [sourceId] marks a downloaded free book ([Books.sourceId]).
  /// [scanned] is true when most pages had no text: the user is told why its
  /// words can't be tapped.
  Future<({Book book, bool scanned})> importPdf(
    String sourcePath, {
    String? title,
    String? sourceId,
    void Function(double progress)? onProgress,
  }) {
    _pdfImportsPending++;
    final imported = _pdfImports
        .then(
          (_) => _importPdf(
            sourcePath,
            title: title,
            sourceId: sourceId,
            onProgress: onProgress,
          ),
        )
        .whenComplete(() => _pdfImportsPending--);
    _pdfImports = imported.then((_) {}, onError: (_) {});
    return imported;
  }

  /// Adds a PDF from shared storage as a linked book. Only the page count and
  /// dimensions are indexed here; PDF pages are rasterized in memory when the
  /// reader displays them. Text extraction across every page is deferred so a
  /// large linked PDF can enter the library without a long blocking scan.
  Future<Book?> addExternalLinkedPdf(
    String sourcePath, {
    void Function(double progress)? onProgress,
  }) async {
    final source = File(sourcePath).absolute;
    if (!await source.exists()) {
      throw FileSystemException(
        'The linked PDF is no longer available.',
        sourcePath,
      );
    }
    final canonicalPath = source.resolveSymbolicLinksSync();
    for (final existing in await getAllBooks()) {
      if (existing.bookType != 'manga') continue;
      try {
        final cached = await MangaCacheStore.read(
          p.join(existing.filePath, mangaPagesCacheFileName),
        );
        if (cached.linkedPdfFilePath == canonicalPath) {
          await _cacheLinkedPdfCoverIfMissing(existing, canonicalPath);
          return null;
        }
      } catch (_) {
        // A damaged cache cannot claim this source.
      }
    }

    final pdf = await PdfPages.open(canonicalPath);
    try {
      _requirePages(pdf.pageCount);
      final pages = <MokuroPage>[];
      for (var index = 0; index < pdf.pageCount; index++) {
        final size = pdf.pageSize(index, widthPx: _pdfPageWidthPx);
        pages.add(
          MokuroPage(
            pageIndex: index,
            imageFileName: CbzParser.pageFileName(index + 1, 'page.jpg'),
            imgWidth: size.width,
            imgHeight: size.height,
            blocks: const [],
          ),
        );
        onProgress?.call((index + 1) / pdf.pageCount);
      }

      return await _inNewImportDir('manga', (dir) async {
        final book = await _saveMangaBook(
          dir,
          MokuroBook(
            title: p.basenameWithoutExtension(canonicalPath),
            imageDirPath: 'linked-pdf://$canonicalPath',
            linkedPdfFilePath: canonicalPath,
            pages: pages,
            fromPdf: true,
          ),
        );
        await _storeLinkedCover(
          book.id,
          await pdf.renderBytes(0, widthPx: 512),
        );
        return (await getBookById(book.id))!;
      });
    } finally {
      await pdf.close();
    }
  }

  Future<({Book book, bool scanned})> _importPdf(
    String sourcePath, {
    String? title,
    String? sourceId,
    void Function(double progress)? onProgress,
  }) async {
    final name = title ?? p.basenameWithoutExtension(sourcePath);
    return _inNewImportDir('manga', (dir) async {
      final imagesDir = await Directory(p.join(dir.path, 'images')).create();
      final pdf = await PdfPages.open(sourcePath);
      try {
        final pages = <MokuroPage>[];
        final writes = <Future<void>>[];
        var verticalPages = 0;
        for (var i = 0; i < pdf.pageCount; i++) {
          final fileName = CbzParser.pageFileName(i + 1, 'page.jpg');
          final page = await pdf.render(
            i,
            widthPx: _pdfPageWidthPx,
            outPath: p.join(imagesDir.path, fileName),
          );
          // Pages encode while the next renders, a few at a time (each one
          // waiting holds its pixels). ignore(): a failure surfaces when it
          // is awaited, not as an unhandled error before that.
          writes.add(page.written..ignore());
          if (writes.length >= 3) await writes.removeAt(0);
          final blocks = pdfPageBlocks(page.glyphs);
          if (blocks.isNotEmpty && blocks.first.vertical) verticalPages++;
          pages.add(
            MokuroPage(
              pageIndex: i,
              imageFileName: fileName,
              imgWidth: page.width,
              imgHeight: page.height,
              blocks: blocks,
            ),
          );
          onProgress?.call((i + 1) / pdf.pageCount);
        }
        await Future.wait(writes);
        _requirePages(pages.length);
        final pagesWithText = [
          for (final page in pages) page.blocks.isNotEmpty,
        ];
        final textPages = pagesWithText.where((text) => text).length;
        final book = await _saveMangaBook(
          dir,
          MokuroBook(
            title: name,
            imageDirPath: imagesDir.path,
            ocrSource: 'pdf',
            ocrCompleted: textPages == pages.length,
            pages: pages,
            fromPdf: true,
          ),
          coverImagePath: p.join(imagesDir.path, pages.first.imageFileName),
          // Vertical books turn right to left. A scanned PDF has no text to
          // tell, so it follows the reader's manga setting.
          pageProgressionDirection: textPages == 0
              ? null
              : verticalPages * 2 >= textPages
              ? 'rtl'
              : 'ltr',
          sourceId: sourceId,
        );
        return (book: book, scanned: pdfLooksScanned(pagesWithText));
      } finally {
        await pdf.close();
      }
    });
  }

  /// Page images for imported PDFs: about 210 dpi on an A5 page, sharp on
  /// phones and tablets.
  static const _pdfPageWidthPx = 1240;

  /// Writes a manga-type book's `pages_cache.json` into [dir] and inserts
  /// its Books row. Pages with text are word-segmented first; Mokuro text
  /// also gets the backup that Delete OCR restores after an OCR run replaced
  /// it. (A PDF's own text is backed up only when OCR first runs, by
  /// [backupOriginalMokuroOcrIfNeeded]: most text PDFs never see OCR, and
  /// the copy would double their cache.)
  Future<Book> _saveMangaBook(
    Directory dir,
    MokuroBook mokuroBook, {
    String? coverImagePath,
    String? pageProgressionDirection,
    String? sourceId,
  }) async {
    var book = mokuroBook;
    String? cacheJson;
    if (book.pages.any((page) => page.blocks.isNotEmpty)) {
      // Segment words with MeCab off the UI isolate, exactly as the
      // mokuro folder import does. Without MeCab it returns no cache, and
      // the pages are segmented when the book opens.
      final segmented = await MokuroWordSegmenter.segmentBookInBackground(book);
      book = segmented.book;
      cacheJson = segmented.cacheJson;
    }
    cacheJson ??= jsonEncode(book.toJson());

    final cacheBytes = utf8.encode(cacheJson);
    await writeBytesAtomic(
      File(p.join(dir.path, mangaPagesCacheFileName)),
      cacheBytes,
    );
    final linkedArchivePath =
        book.linkedArchiveFilePath ?? book.safArchiveRelativePath;
    if (linkedArchivePath != null) {
      await writeBytesAtomic(
        File(p.join(dir.path, safArchiveLinkMarkerFileName)),
        utf8.encode(linkedArchivePath),
      );
    }
    if (book.ocrSource == 'mokuro') {
      await writeBytesAtomic(
        File(p.join(dir.path, originalMokuroOcrBackupFileName)),
        cacheBytes,
      );
    }
    debugPrint('[MangaImport] Cached ${book.pages.length} pages');

    final bookId = await _db
        .into(_db.books)
        .insert(
          BooksCompanion.insert(
            title: book.title,
            filePath: dir.path,
            bookType: const Value('manga'),
            coverImagePath: Value.absentIfNull(coverImagePath),
            totalPages: Value(book.pages.length),
            pageProgressionDirection: Value.absentIfNull(
              pageProgressionDirection,
            ),
            sourceId: Value.absentIfNull(sourceId),
          ),
        );
    return (await getBookById(bookId))!;
  }

  /// Build OCR-backed pages from an embedded `.mokuro` manifest, pairing
  /// each page's `img_path` basename with an extracted image. Returns null —
  /// falling back to the no-OCR import — when the manifest is unreadable,
  /// empty, or references an image the archive did not contain (a stale or
  /// mismatched manifest must never silently drop pages).
  @visibleForTesting
  static Future<List<MokuroPage>?> pagesFromEmbeddedMokuro(
    CbzMetadata cbzMeta,
  ) async {
    try {
      final json =
          jsonDecode(await File(cbzMeta.mokuroJsonPath!).readAsString())
              as Map<String, dynamic>;
      final pagesJson = json['pages'];
      if (pagesJson is! List || pagesJson.isEmpty) return null;

      final extracted = cbzMeta.imageFileNames.toSet();
      // img_path is relative to the volume folder, which the archive may
      // wrap in a folder of its own: match the end of each page's archive
      // path, so ch1/001.jpg and ch2/001.jpg find their own images. Older
      // manifests that don't match the archive's layout pair by file name.
      String? extractedNameFor(String imgPath) {
        final wanted = p.posix.normalize(imgPath.replaceAll('\\', '/'));
        for (final MapEntry(key: name, value: path)
            in cbzMeta.archivePaths.entries) {
          final archived = path.replaceAll('\\', '/');
          if (archived == wanted || archived.endsWith('/$wanted')) return name;
        }
        final fileName = p.posix.basename(wanted);
        return extracted.contains(fileName) ? fileName : null;
      }

      final pages = <MokuroPage>[];
      for (final pageJson in pagesJson) {
        if (pageJson is! Map<String, dynamic>) continue;
        final imgPath = pageJson['img_path'];
        if (imgPath is! String) continue;
        final imageFileName = extractedNameFor(imgPath);
        if (imageFileName == null) return null;
        final imgWidth = pageJson['img_width'];
        final imgHeight = pageJson['img_height'];
        final dimensions = cbzMeta.dimensionsOf(imageFileName);
        final rawBlocks = pageJson['blocks'];
        pages.add(
          MokuroPage(
            pageIndex: pages.length,
            imageFileName: imageFileName,
            ocr: MokuroPage.importedOcrState(pageJson),
            imgWidth: imgWidth is num && imgWidth > 0
                ? imgWidth.toInt()
                : dimensions?.width ?? 0,
            imgHeight: imgHeight is num && imgHeight > 0
                ? imgHeight.toInt()
                : dimensions?.height ?? 0,
            blocks: rawBlocks is List
                ? rawBlocks
                      .whereType<Map<String, dynamic>>()
                      .map(MokuroTextBlock.fromOcrJson)
                      .toList()
                : const <MokuroTextBlock>[],
          ),
        );
      }
      return pages.isEmpty ? null : pages;
    } catch (e) {
      debugPrint(
        '[CbzImport] Embedded .mokuro unusable, importing without OCR: $e',
      );
      return null;
    }
  }

  /// Convert an imported image-only (fixed-layout) EPUB into a manga book,
  /// in place on the same Books row.
  Future<Book> convertEpubToManga(Book book) async {
    if (book.bookType != 'epub') {
      throw ArgumentError('Only EPUB books can be converted, got $book');
    }
    final contentDir = book.filePath;
    if (!await Directory(contentDir).exists()) {
      throw FileSystemException(
        'EPUB content is missing — re-import the book',
        contentDir,
      );
    }
    final bookDir = p.dirname(contentDir);

    // Spine scanning and the image moves touch every page file — keep them
    // off the UI isolate. Throws EpubNotMangaException for non-manga EPUBs.
    final pages = await compute(applyEpubMangaConversion, (
      contentDir,
      bookDir,
    ));

    final imageDirPath = p.join(bookDir, 'images');
    final mokuroBook = MokuroBook(
      title: book.title,
      imageDirPath: imageDirPath,
      ocrCompleted: false,
      pages: pages,
    );
    await writeStringAtomic(
      File(p.join(bookDir, mangaPagesCacheFileName)),
      jsonEncode(mokuroBook.toJson()),
    );

    // Only after the manga payload is fully on disk does the row flip; the
    // stale epub reading position is meaningless for a page-based book.
    await (_db.update(_db.books)..where((t) => t.id.equals(book.id))).write(
      BooksCompanion(
        bookType: const Value('manga'),
        filePath: Value(bookDir),
        coverImagePath: Value(p.join(imageDirPath, pages.first.imageFileName)),
        totalPages: Value(pages.length),
        lastReadCfi: const Value(null),
        readProgress: const Value(0.0),
      ),
    );

    // Best-effort cleanup of the now-unused EPUB payload; a failure here
    // leaves dead bytes that deleteBook removes later, never a broken book.
    try {
      await Directory(contentDir).delete(recursive: true);
    } catch (_) {}
    try {
      await for (final entry in Directory(bookDir).list()) {
        if (entry is File && p.extension(entry.path).toLowerCase() == '.epub') {
          await entry.delete();
        }
      }
    } catch (_) {}

    return (await getBookById(book.id))!;
  }

  /// Build a CBZ of [book]'s pages in a temp file named [fileName], its
  /// ComicInfo.xml reading right to left when [rtl].
  ///
  /// Returns the temp file path and the number of pages written. The caller
  /// owns sharing and deleting the file. Throws [EmptyMangaExportException]
  /// or [SafMangaExportUnsupportedException] for books that cannot export.
  Future<(String, int)> exportMangaCbz(
    Book book, {
    required String fileName,
    required bool rtl,
  }) async {
    if (book.bookType != 'manga') {
      throw ArgumentError('Only manga books can be exported, got $book');
    }
    final outPath = p.join((await getTemporaryDirectory()).path, fileName);
    // The zip streams every page file — keep it off the UI isolate.
    final pageCount = await compute(_writeCbzForExport, (
      book.filePath,
      outPath,
      book.title,
      rtl,
    ));
    return (outPath, pageCount);
  }

  /// Copies the manifest's page images into `<cacheDir>/pages/`, the layout a
  /// full restore gives a linked manga it adopts, and returns that directory.
  /// Names that would land outside it (a hostile `img_path`) are skipped, and
  /// so are pages the folder lacks (e.g. one a sync client never finished
  /// downloading): the reader shows them as missing, as it does for a manga
  /// linked in place on Android.
  @visibleForTesting
  static Future<String> copyPagesInto(
    Directory cacheDir,
    MokuroBookManifest manifest,
  ) async {
    final pagesDir = Directory(
      p.join(cacheDir.path, FullBackupManifest.linkedPagesDirName),
    );
    await pagesDir.create();
    for (final name in manifest.imageFileNames) {
      final dest = File(p.join(pagesDir.path, name));
      if (!p.isWithin(pagesDir.path, dest.path)) continue;
      final source = File(p.join(manifest.imageDirPath, name));
      if (!await source.exists()) continue;
      await dest.parent.create(recursive: true);
      await source.copy(dest.path);
    }
    return pagesDir.path;
  }

  /// Shared mokuro import: pages copied in on iOS, cover found, then saved.
  Future<Book> _importManifestWithPages(
    MokuroBookManifest manifest,
    List<MokuroPage> rawPages,
  ) async {
    _requirePages(rawPages.length);
    return _inNewImportDir('manga', (cacheDir) async {
      // iOS grants a picked folder for this session only (a security-scoped
      // URL), so a manga linked in place would be unreadable after a
      // relaunch. Copy its pages in instead.
      final imageDirPath = Platform.isIOS && manifest.safTreeUri == null
          ? await copyPagesInto(cacheDir, manifest)
          : manifest.imageDirPath;

      // Cover = the first existing name in CbzParser.coverCandidates order;
      // the full restore applies the same rule to pages it adopts.
      String? coverImagePath;
      if (manifest.imageFileNames.isNotEmpty) {
        for (final fileName in CbzParser.coverCandidates(
          manifest.imageFileNames,
        )) {
          if (manifest.safTreeUri != null &&
              manifest.safImageDirRelativePath != null) {
            final relPath = p.posix.join(
              manifest.safImageDirRelativePath!,
              fileName,
            );
            final exists = await AndroidSafService.existsInTreePath(
              manifest.safTreeUri!,
              relPath,
            );
            if (!exists) continue;

            final uri = await AndroidSafService.getDocumentUriInTree(
              manifest.safTreeUri!,
              relPath,
            );
            if (uri != null) {
              coverImagePath = uri;
              break;
            }
          } else {
            final candidatePath = p.join(imageDirPath, fileName);
            if (await File(candidatePath).exists()) {
              coverImagePath = candidatePath;
              break;
            }
          }
        }
      }

      return _saveMangaBook(
        cacheDir,
        MokuroBook(
          title: manifest.title,
          imageDirPath: imageDirPath,
          safTreeUri: manifest.safTreeUri,
          safImageDirRelativePath: manifest.safImageDirRelativePath,
          ocrSource: 'mokuro',
          ocrCompleted: rawPages.every(
            (page) => page.ocr?['completed'] != false,
          ),
          pages: rawPages,
        ),
        coverImagePath: coverImagePath,
      );
    });
  }

  // ──────────────── Update ────────────────

  /// Process-wide hook fired after every progress write, wired by the sync
  /// feature to push linked books' progress to their server. Static because
  /// more than one BookRepository instance exists (library + reader).
  static void Function(int bookId)? onProgressWritten;

  /// Update reading progress (CFI / scroll position and percentage).
  ///
  /// [href]/[hrefProgression] are the EPUB reader's current spine item and
  /// position within it (0..1) — the locator server progress APIs speak.
  Future<void> updateProgress(
    int bookId,
    String cfi, {
    double? progress,
    String? href,
    double? hrefProgression,
  }) async {
    await (_db.update(_db.books)..where((t) => t.id.equals(bookId))).write(
      BooksCompanion(
        lastReadCfi: Value(cfi),
        readProgress: progress != null ? Value(progress) : const Value.absent(),
        lastReadHref: href != null ? Value(href) : const Value.absent(),
        lastReadProgression: hrefProgression != null
            ? Value(hrefProgression)
            : const Value.absent(),
        lastReadAt: Value(DateTime.now()),
      ),
    );
    onProgressWritten?.call(bookId);
  }

  /// Saves an audiobook's exact resume point in the existing backup-friendly
  /// locator and progress columns.
  Future<void> updateAudioProgress(
    int bookId, {
    required int positionMs,
    required int durationMs,
  }) async {
    final safeDurationMs = durationMs.clamp(0, 1 << 62).toInt();
    final safePositionMs = positionMs
        .clamp(0, safeDurationMs > 0 ? safeDurationMs : 1 << 62)
        .toInt();
    await (_db.update(_db.books)..where((book) => book.id.equals(bookId)))
        .write(
          BooksCompanion(
            lastReadCfi: Value('audio:$safePositionMs'),
            readProgress: Value(
              safeDurationMs > 0
                  ? (safePositionMs / safeDurationMs).clamp(0.0, 1.0)
                  : 0,
            ),
            lastReadAt: Value(DateTime.now()),
          ),
        );
  }

  /// Update total pages count.
  Future<void> updateTotalPages(int bookId, int totalPages) =>
      (_db.update(_db.books)..where((t) => t.id.equals(bookId))).write(
        BooksCompanion(totalPages: Value(totalPages)),
      );

  /// Update the book title (rename).
  Future<void> updateTitle(int bookId, String title) =>
      (_db.update(_db.books)..where((t) => t.id.equals(bookId))).write(
        BooksCompanion(title: Value(title)),
      );

  /// Backfill language metadata for a legacy book (imported before v8).
  Future<void> backfillLanguage(
    int bookId, {
    required String? language,
    required String? pageProgressionDirection,
    required String? primaryWritingMode,
    required bool? hasVerticalCss,
  }) => (_db.update(_db.books)..where((t) => t.id.equals(bookId))).write(
    BooksCompanion(
      language: Value(language),
      pageProgressionDirection: Value(pageProgressionDirection),
      primaryWritingMode: Value(primaryWritingMode),
      hasVerticalCss: Value(hasVerticalCss),
    ),
  );

  /// Saves a book's own page direction (`null` returns it to the default).
  Future<void> updateReadingDirectionOverride(int bookId, String? direction) =>
      (_db.update(_db.books)..where((t) => t.id.equals(bookId))).write(
        BooksCompanion(overrideReadingDirection: Value(direction)),
      );

  /// Saves a manga's "Shift pairs by one page" choice (Spread view).
  Future<void> updateMangaSpreadShift(int bookId, bool shift) =>
      (_db.update(_db.books)..where((t) => t.id.equals(bookId))).write(
        BooksCompanion(mangaSpreadShift: Value(shift)),
      );

  Future<void> setFavorite(int bookId, bool favorite) =>
      (_db.update(_db.books)..where((t) => t.id.equals(bookId))).write(
        BooksCompanion(isFavorite: Value(favorite)),
      );

  Future<int> getRating(int bookId) async {
    final row = await _db
        .customSelect(
          'SELECT rating FROM book_ratings WHERE book_id = ?',
          variables: [Variable.withInt(bookId)],
        )
        .getSingleOrNull();
    return (row?.read<int>('rating') ?? 0).clamp(0, 5).toInt();
  }

  Future<void> setRating(int bookId, int rating) => _db.customStatement(
    'INSERT INTO book_ratings (book_id, rating) VALUES (?, ?) '
    'ON CONFLICT(book_id) DO UPDATE SET rating = excluded.rating',
    [bookId, rating.clamp(0, 5).toInt()],
  );

  Future<String> getRatingComment(int bookId) async {
    final row = await _db
        .customSelect(
          'SELECT comment FROM book_ratings WHERE book_id = ?',
          variables: [Variable.withInt(bookId)],
        )
        .getSingleOrNull();
    return row?.read<String>('comment') ?? '';
  }

  Future<void> setRatingComment(int bookId, String comment) =>
      _db.customStatement(
        'INSERT INTO book_ratings (book_id, rating, comment) VALUES (?, 0, ?) '
        'ON CONFLICT(book_id) DO UPDATE SET comment = excluded.comment',
        [bookId, comment.trim()],
      );

  /// Save per-book display overrides (verticalText, readingDirection,
  /// and furiganaMode).
  ///
  /// Pass `null` to clear an override and revert to the book's default.
  Future<void> updateDisplayOverrides(
    int bookId, {
    required bool? verticalText,
    required String? readingDirection,
    Value<String?> furiganaMode = const Value.absent(),
  }) => (_db.update(_db.books)..where((t) => t.id.equals(bookId))).write(
    BooksCompanion(
      overrideVerticalText: Value(verticalText),
      overrideReadingDirection: Value(readingDirection),
      furiganaMode: furiganaMode,
    ),
  );

  /// Update the cover image path (custom cover).
  Future<void> updateCoverImagePath(int bookId, String? path) =>
      (_db.update(_db.books)..where((t) => t.id.equals(bookId))).write(
        BooksCompanion(coverImagePath: Value(path)),
      );

  // ──────────────── Manga OCR ────────────────

  /// Re-run MeCab word segmentation on an existing manga book.
  ///
  /// Reads the cached page data, runs
  /// [MokuroWordSegmenter.segmentBookInBackground] to re-segment (it
  /// replaces each block's words wholesale), and writes back the updated
  /// cache.
  Future<void> reprocessMangaOcr(Book book) async {
    if (book.bookType != 'manga') return;

    final cacheFile = File(p.join(book.filePath, mangaPagesCacheFileName));
    if (!await cacheFile.exists()) {
      throw Exception('Pages cache not found. Try re-importing this manga.');
    }

    final content = await cacheFile.readAsString();
    final mokuroBook = await decodeMangaCache(content);

    // Re-run segmentation; the worker isolate also encodes the updated
    // cache JSON. Existing contentBounds (if any) are preserved by
    // MokuroPage.copyWith through the segmentation pipeline, and if MeCab
    // is unavailable the book comes back untouched (keeping the current
    // words is strictly better than wiping them).
    final (book: updated, cacheJson: updatedJson) =
        await MokuroWordSegmenter.segmentBookInBackground(mokuroBook);
    if (updatedJson == null) {
      debugPrint(
        '[MangaOCR] MeCab unavailable — cache left untouched '
        'for "${book.title}"',
      );
      return;
    }

    await MangaCacheStore.merge(cacheFile, before: content, after: updatedJson);

    debugPrint(
      '[MangaOCR] Reprocessed ${updated.pages.length} pages '
      'for "${book.title}"',
    );
  }

  /// Whether text from [ocrSource] came with the book (Mokuro's OCR, a
  /// PDF's own text layer) rather than from an OCR run in the app. Only
  /// that text is backed up, for Delete OCR to restore.
  static bool isOriginalText(String? ocrSource) =>
      ocrSource == 'mokuro' || ocrSource == 'pdf';

  /// Backs up the text [book] came with (see [isOriginalText]) before an
  /// OCR run changes it, unless a backup exists already.
  Future<void> backupOriginalMokuroOcrIfNeeded(Book book) async {
    if (book.bookType != 'manga') return;

    final cacheFile = File(p.join(book.filePath, mangaPagesCacheFileName));
    if (!await cacheFile.exists()) {
      throw Exception('Pages cache not found. Try re-importing this manga.');
    }

    final backupFile = File(
      p.join(book.filePath, originalMokuroOcrBackupFileName),
    );
    if (await backupFile.exists()) {
      return;
    }

    final content = await cacheFile.readAsString();
    final mokuroBook = await decodeMangaCache(content);
    if (!isOriginalText(mokuroBook.ocrSource)) {
      return;
    }

    await writeStringAtomic(backupFile, content);
    debugPrint('[MangaOCR] Backed up the original text of book ${book.id}');
  }

  Future<bool> restoreOriginalMokuroOcr(Book book) async {
    if (book.bookType != 'manga') return false;

    final cacheFile = File(p.join(book.filePath, mangaPagesCacheFileName));
    if (!await cacheFile.exists()) {
      throw Exception('Pages cache not found. Try re-importing this manga.');
    }

    final backupFile = File(
      p.join(book.filePath, originalMokuroOcrBackupFileName),
    );
    if (!await backupFile.exists()) {
      return false;
    }

    final content = await backupFile.readAsString();
    await decodeMangaCache(content); // Validate the backup first.

    await MangaCacheStore.reset(cacheFile, book.id, content);
    debugPrint('[MangaOCR] Restored original Mokuro OCR for "${book.title}"');
    return true;
  }

  /// Remove OCR data from all pages in a manga cache file.
  ///
  /// Keeps page metadata (image dimensions, content bounds) and clears only
  /// OCR text blocks/word overlays so OCR can be run again from scratch.
  Future<void> clearMangaOcr(Book book) async {
    if (book.bookType != 'manga') return;

    final cacheFile = File(p.join(book.filePath, mangaPagesCacheFileName));
    if (!await cacheFile.exists()) {
      throw Exception('Pages cache not found. Try re-importing this manga.');
    }

    final content = await cacheFile.readAsString();
    final mokuroBook = await decodeMangaCache(content);

    final clearedPages = mokuroBook.pages
        .map(
          (page) =>
              page.copyWith(blocks: const [], ocr: const {'completed': false}),
        )
        .toList();

    final updated = mokuroBook.copyWith(
      ocrSource: null,
      ocrCompleted: false,
      pages: clearedPages,
    );

    await MangaCacheStore.reset(
      cacheFile,
      book.id,
      jsonEncode(updated.toJson()),
    );
    debugPrint('[MangaOCR] Cleared OCR for "${book.title}"');
  }

  /// Compute and cache auto-crop bounds on demand for a manga book.
  ///
  /// Returns `true` if bounds were computed and cache was updated.
  /// Returns `false` if bounds already existed (no work performed).
  Future<bool> ensureMangaAutoCropComputed(
    Book book, {
    bool force = false,
    int whiteThreshold = 240,
  }) async {
    if (book.bookType != 'manga') return false;

    final cacheFile = File(p.join(book.filePath, mangaPagesCacheFileName));
    if (!await cacheFile.exists()) {
      throw Exception('Pages cache not found. Try re-importing this manga.');
    }

    final content = await cacheFile.readAsString();
    final mokuroBook = await decodeMangaCache(content);

    if (!force &&
        mokuroBook.autoCropVersion >= MokuroBook.currentAutoCropVersion) {
      return false;
    }

    final withBounds =
        mokuroBook.safTreeUri != null &&
            mokuroBook.safImageDirRelativePath != null
        ? await MokuroParser.computeAllContentBoundsSaf(
            mokuroBook.pages,
            mokuroBook.safTreeUri!,
            mokuroBook.safImageDirRelativePath!,
            whiteThreshold: whiteThreshold,
          )
        : await MokuroParser.computeAllContentBounds(
            mokuroBook.pages,
            mokuroBook.imageDirPath,
            whiteThreshold: whiteThreshold,
          );

    final updated = mokuroBook.copyWith(
      autoCropVersion: MokuroBook.currentAutoCropVersion,
      pages: withBounds,
    );

    await MangaCacheStore.merge(
      cacheFile,
      before: content,
      after: jsonEncode(updated.toJson()),
    );
    debugPrint(
      '[MangaAutoCrop] Computed bounds for ${withBounds.length} pages '
      'for "${book.title}"',
    );
    return true;
  }

  // ──────────────── Delete ────────────────

  /// Delete a book and its cached/extracted files.
  ///
  /// For EPUB: deletes the entire book directory (copied files).
  /// For manga: deletes only the cache directory. Original images are
  /// kept since they belong to the user.
  Future<void> deleteBook(int bookId) async {
    // iOS scans run in the app; without the stop request a scan of this
    // book keeps going and writes into the folder deleted below.
    if (LocalMangaOcr.available ||
        defaultTargetPlatform == TargetPlatform.iOS) {
      await clearOcrTaskState(bookId);
    }
    final book = await getBookById(bookId);
    if (book != null &&
        (SafBookReference.decode(book.filePath) != null ||
            ExternalBookReference.decode(book.filePath) != null ||
            AndroidSafService.isContentUri(book.filePath))) {
      try {
        final supportDirectory = await getApplicationSupportDirectory();
        final linkedCoverDirectory = Directory(
          p.join(supportDirectory.path, 'linked_covers', '$bookId'),
        );
        if (await linkedCoverDirectory.exists()) {
          await linkedCoverDirectory.delete(recursive: true);
        }
      } catch (_) {
        // A cover is disposable cache data; keep deleting the book row.
      }
    }
    if (book != null &&
        SafBookReference.decode(book.filePath) == null &&
        ExternalBookReference.decode(book.filePath) == null &&
        !AndroidSafService.isContentUri(book.filePath)) {
      // Manga rows store the import dir itself; EPUB rows store its
      // `content/` subdir. The name guard makes it impossible for a
      // malformed row to resolve to the books root — and deletes the
      // wrapper even when `content/` is already gone (stale installs
      // used to strand it with the full copied .epub inside).
      final dir = Directory(
        book.bookType == 'manga' ? book.filePath : p.dirname(book.filePath),
      );
      if (importDirName.hasMatch(p.basename(dir.path)) && await dir.exists()) {
        await dir.delete(recursive: true);
      }
    }

    // Clean up bookmarks, highlights and collection memberships for this book
    await (_db.delete(
      _db.bookCollections,
    )..where((t) => t.bookId.equals(bookId))).go();
    await (_db.delete(
      _db.bookmarks,
    )..where((t) => t.bookId.equals(bookId))).go();
    await (_db.delete(
      _db.highlights,
    )..where((t) => t.bookId.equals(bookId))).go();

    await _db.customStatement('DELETE FROM book_ratings WHERE book_id = ?', [
      bookId,
    ]);

    await (_db.delete(_db.books)..where((t) => t.id.equals(bookId))).go();
  }

  // ──────────────── Orphan sweep ────────────────

  static const trashDirName = '.trash';
  static const _trashRetention = Duration(days: 14);

  /// Quarantines import directories under `books/` that no book row
  /// references — leftovers of failed or process-killed imports — and
  /// hard-deletes previously quarantined entries after [_trashRetention].
  ///
  /// Deliberately paranoid: it aborts outright whenever the database cannot
  /// be trusted to enumerate every live book (empty table, or any row whose
  /// path yields no `books/<dir>` segment), skips anything younger than
  /// [minAge] (age comes from the timestamp embedded in every import dir
  /// name), and skips dirs registered in [inFlightImportDirNames].
  /// Never throws. Returns the number of directories quarantined.
  Future<int> sweepOrphanImportDirs({
    Duration minAge = const Duration(days: 7),
  }) async {
    try {
      final booksRoot = await _booksRootDir();
      if (!await booksRoot.exists()) return 0;

      // An empty table alongside existing files can mean the database was
      // lost (e.g. a partial restore) while the books survived — never
      // treat that as "everything is an orphan".
      final books = await getAllBooks();
      if (books.isEmpty) return 0;

      final referenced = <String>{};
      for (final book in books) {
        if (SafBookReference.decode(book.filePath) != null ||
            ExternalBookReference.decode(book.filePath) != null ||
            AndroidSafService.isContentUri(book.filePath)) {
          continue;
        }
        final own = claimedDirNames(book.filePath).toList();
        if (own.isEmpty) {
          // Parsing that can't see a live book can't be trusted to clear
          // anything — abort, and make the permanently dead sweep visible.
          return 0;
        }
        referenced.addAll(own);
        final cover = book.coverImagePath;
        // Covers are best-effort: they may legitimately live outside
        // books/ or be a content:// URI, which yields no segments.
        if (cover != null) referenced.addAll(claimedDirNames(cover));
      }

      final trashDir = Directory(p.join(booksRoot.path, trashDirName));
      final trashDeleted = await _emptyExpiredTrash(trashDir);

      final now = DateTime.now();
      var quarantined = 0;
      await for (final entity in booksRoot.list(followLinks: false)) {
        if (entity is! Directory) continue;
        final name = p.basename(entity.path);
        final match = importDirName.firstMatch(name);
        if (match == null) continue;
        if (inFlightImportDirNames.contains(name)) continue;
        if (referenced.contains(name)) continue;
        final createdMs = int.tryParse(match.group(1)!);
        if (createdMs == null) continue;
        final created = DateTime.fromMillisecondsSinceEpoch(createdMs);
        // Also skips future timestamps (negative difference).
        if (now.difference(created) < minAge) continue;
        try {
          await trashDir.create(recursive: true);
          await entity.rename(
            p.join(trashDir.path, '${now.millisecondsSinceEpoch}_$name'),
          );
          quarantined++;
        } catch (_) {
          // Best-effort per entry.
        }
      }

      // ponytail: no restore UI — recovery within the retention window is
      // manual (adb / support); add UI only if a detection bug ever fires.
      if (quarantined > 0 || trashDeleted > 0) {}
      return quarantined;
    } catch (e) {
      return 0;
    }
  }

  /// Deletes `.trash` entries older than [_trashRetention]. An entry must
  /// be `<ms>_<name>` where `<name>` satisfies [importDirName] — the same
  /// predicate every other deletion decision consults; anything else is
  /// never deleted.
  static Future<int> _emptyExpiredTrash(Directory trashDir) async {
    if (!await trashDir.exists()) return 0;
    final now = DateTime.now();
    var deleted = 0;
    await for (final entity in trashDir.list(followLinks: false)) {
      final name = p.basename(entity.path);
      final sep = name.indexOf('_');
      if (sep <= 0) continue;
      final quarantinedMs = int.tryParse(name.substring(0, sep));
      if (quarantinedMs == null) continue;
      if (!importDirName.hasMatch(name.substring(sep + 1))) continue;
      final quarantinedAt = DateTime.fromMillisecondsSinceEpoch(quarantinedMs);
      if (now.difference(quarantinedAt) < _trashRetention) continue;
      try {
        await entity.delete(recursive: true);
        deleted++;
      } catch (_) {
        // Best-effort per entry.
      }
    }
    return deleted;
  }
}
