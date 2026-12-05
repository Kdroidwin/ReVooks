import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mekuru/core/database/database_provider.dart';
import 'package:flutter/foundation.dart';
import 'package:mekuru/features/backup/data/services/backup_serializer.dart';
import 'package:mekuru/features/backup/presentation/providers/backup_providers.dart';
import 'package:mekuru/features/library/data/repositories/book_repository.dart';
import 'package:mekuru/features/library/data/repositories/collection_repository.dart';
import 'package:mekuru/features/library/data/services/linked_library_folder_sync.dart';
import 'package:mekuru/features/library/data/services/kindle_book_formats.dart';
import 'package:mekuru/features/manga/presentation/widgets/scanned_pdf_notice.dart';
import 'package:mekuru/features/settings/data/services/app_settings_storage.dart';
import 'package:mekuru/features/settings/presentation/providers/app_settings_providers.dart';
import 'package:mekuru/l10n/generated/app_localizations.dart';
import 'package:mekuru/core/services/operation_helpers.dart';
import 'package:mekuru/features/library/data/models/collection.dart'
    show
        isLibraryCategoryName,
        libraryCategoryNameFromStoredName,
        isLibraryTagName,
        libraryTagNameFromStoredName;
import 'package:mekuru/main.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart' show PdfException, PdfPasswordException;
import 'package:rar_reader/rar_reader.dart'
    show RarEncryptedException, RarSolidUnsupportedException;
import 'package:shared_preferences/shared_preferences.dart';

// ──────────────── Sort ────────────────

/// Sort orders available in the library.
enum LibrarySortOrder { dateAdded, lastRead, alphabetical }

LibrarySortOrder _sortOrderFromString(String? value) => switch (value) {
  'lastRead' => LibrarySortOrder.lastRead,
  'alphabetical' => LibrarySortOrder.alphabetical,
  _ => LibrarySortOrder.dateAdded,
};

String librarySortLabel(AppLocalizations l10n, LibrarySortOrder order) =>
    switch (order) {
      LibrarySortOrder.dateAdded => l10n.librarySortDateImported,
      LibrarySortOrder.lastRead => l10n.librarySortRecentlyRead,
      LibrarySortOrder.alphabetical => l10n.librarySortAlphabetical,
    };

/// Manages the library sort order, persisted via app settings.
class LibrarySortNotifier extends Notifier<LibrarySortOrder> {
  bool _hasLoaded = false;

  @override
  LibrarySortOrder build() => LibrarySortOrder.dateAdded;

  Future<void> loadPersistedSort() async {
    if (_hasLoaded) return;
    _hasLoaded = true;
    final stored = await ref.read(appSettingsStorageProvider).loadSortOrder();
    if (stored != null) state = _sortOrderFromString(stored);
  }

  void setSortOrder(LibrarySortOrder order) {
    state = order;
    unawaited(ref.read(appSettingsStorageProvider).saveSortOrder(order.name));
  }
}

final librarySortProvider =
    NotifierProvider<LibrarySortNotifier, LibrarySortOrder>(
      LibrarySortNotifier.new,
    );

String libraryGridEntryKey(Object entry) => switch (entry) {
  Book book => 'book:${book.id}',
  Collection collection => 'collection:${collection.id}',
  _ => throw ArgumentError.value(entry, 'entry'),
};

List<Object> orderLibraryGridEntries({
  required int? libraryId,
  required List<Object> entries,
  required Map<String, List<String>> savedOrders,
}) {
  final saved = savedOrders['${libraryId ?? 0}'];
  if (saved == null || saved.isEmpty) return entries;
  final byKey = {
    for (final entry in entries) libraryGridEntryKey(entry): entry,
  };
  final ordered = <Object>[
    for (final key in saved)
      if (byKey.containsKey(key)) byKey.remove(key)!,
    ...byKey.values,
  ];
  return ordered;
}

class LibraryGridOrderNotifier extends Notifier<Map<String, List<String>>> {
  static const prefsKey = 'app.library_grid_order.v1';
  bool _loaded = false;

  @override
  Map<String, List<String>> build() => const {};

  Future<void> loadPersisted() async {
    if (_loaded) return;
    _loaded = true;
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(prefsKey);
    if (raw == null) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      state = {
        for (final entry in decoded.entries)
          if (entry.key is String && entry.value is List)
            entry.key as String: [
              for (final key in entry.value as List)
                if (key is String) key,
            ],
      };
    } on FormatException {
      // A corrupt saved order falls back to the chosen sort order.
    }
  }

  void setOrder(int? libraryId, List<String> keys) {
    final next = Map<String, List<String>>.of(state)
      ..['${libraryId ?? 0}'] = List.unmodifiable(keys);
    state = Map.unmodifiable(next);
    unawaited(
      SharedPreferences.getInstance().then(
        (prefs) => prefs.setString(prefsKey, jsonEncode(next)),
      ),
    );
  }

  void clearOrder(int? libraryId) {
    final next = Map<String, List<String>>.of(state)
      ..remove('${libraryId ?? 0}');
    state = Map.unmodifiable(next);
    unawaited(
      SharedPreferences.getInstance().then(
        (prefs) => prefs.setString(prefsKey, jsonEncode(next)),
      ),
    );
  }
}

final libraryGridOrderProvider =
    NotifierProvider<LibraryGridOrderNotifier, Map<String, List<String>>>(
      LibraryGridOrderNotifier.new,
    );

class LibraryCategoryHandlesVisibleNotifier extends Notifier<bool> {
  static const prefsKey = 'app.library_category_drag_handles_visible';
  bool _loaded = false;

  @override
  bool build() => false;

  Future<void> loadPersisted() async {
    if (_loaded) return;
    _loaded = true;
    final prefs = await SharedPreferences.getInstance();
    state = prefs.getBool(prefsKey) ?? false;
  }

  void setVisible(bool visible) {
    state = visible;
    unawaited(
      SharedPreferences.getInstance().then(
        (prefs) => prefs.setBool(prefsKey, visible),
      ),
    );
  }
}

final libraryCategoryHandlesVisibleProvider =
    NotifierProvider<LibraryCategoryHandlesVisibleNotifier, bool>(
      LibraryCategoryHandlesVisibleNotifier.new,
    );

// ──────────────── Collections ────────────────

/// Provider for the collection repository.
final collectionRepositoryProvider = Provider<CollectionRepository>((ref) {
  return CollectionRepository(ref.watch(databaseProvider));
});

/// Reactive stream of all collections, ordered by name.
final collectionsProvider = StreamProvider<List<Collection>>((ref) {
  return ref.watch(collectionRepositoryProvider).watchCollections();
});

/// Reactive stream of all book ↔ collection memberships.
final bookCollectionsProvider = StreamProvider<List<BookCollection>>((ref) {
  return ref.watch(collectionRepositoryProvider).watchMemberships();
});

/// The user-defined order of separate library pages.
class LibraryCategoryOrderNotifier extends Notifier<List<int>> {
  @override
  List<int> build() => PreloadedAppSettings.initialLibraryCategoryOrder;

  void setOrder(List<int> ids) {
    final seen = <int>{};
    final next = [
      for (final id in ids)
        if (seen.add(id)) id,
    ];
    state = next;
    PreloadedAppSettings.initialLibraryCategoryOrder = next;
    unawaited(
      ref.read(appSettingsStorageProvider).saveLibraryCategoryOrder(next),
    );
  }
}

final libraryCategoryOrderProvider =
    NotifierProvider<LibraryCategoryOrderNotifier, List<int>>(
      LibraryCategoryOrderNotifier.new,
    );

/// Collections reserved as separate library pages. Ordinary collections
/// remain folder shelves within each library.
final libraryCategoriesProvider = Provider<List<Collection>>((ref) {
  final collections = ref.watch(collectionsProvider).value ?? const [];
  final orderedIds = ref.watch(libraryCategoryOrderProvider);
  final orderIndex = {
    for (var i = 0; i < orderedIds.length; i++) orderedIds[i]: i,
  };
  final categories = [
    for (final c in collections)
      if (isLibraryCategoryName(c.name)) c,
  ];
  categories.sort((a, b) {
    final aIndex = orderIndex[a.id];
    final bIndex = orderIndex[b.id];
    if (aIndex != null && bIndex != null) return aIndex.compareTo(bIndex);
    if (aIndex != null) return -1;
    if (bIndex != null) return 1;
    return a.name.compareTo(b.name);
  });
  return categories;
});

/// Returns library pages in their saved order. ID 0 is reserved for the
/// original main library, whose database ID is null.
List<Collection?> orderedLibraryPages(
  List<Collection> categories,
  List<int> storedOrder,
) {
  if (storedOrder.isEmpty) return [null, ...categories];
  final byId = {for (final category in categories) category.id: category};
  final ids = <int>[];
  final seen = <int>{};
  for (final id in storedOrder) {
    if ((id == 0 || byId.containsKey(id)) && seen.add(id)) ids.add(id);
  }
  if (seen.add(0)) ids.insert(0, 0);
  for (final category in categories) {
    if (seen.add(category.id)) ids.add(category.id);
  }
  return [
    for (final id in ids)
      if (id == 0) null else byId[id]!,
  ];
}

final regularCollectionsProvider = Provider<List<Collection>>((ref) {
  final collections = ref.watch(collectionsProvider).value ?? const [];
  return [
    for (final c in collections)
      if (!isLibraryCategoryName(c.name) && !isLibraryTagName(c.name)) c,
  ];
});

final libraryTagsProvider = Provider<List<Collection>>((ref) {
  final collections = ref.watch(collectionsProvider).value ?? const [];
  return [
    for (final collection in collections)
      if (isLibraryTagName(collection.name)) collection,
  ]..sort(
    (a, b) => libraryTagNameFromStoredName(
      a.name,
    ).compareTo(libraryTagNameFromStoredName(b.name)),
  );
});

final libraryCategoryIdsProvider = Provider<Set<int>>((ref) {
  return {
    for (final category in ref.watch(libraryCategoriesProvider)) category.id,
  };
});

/// The active library page, persisted separately from book data. A null ID
/// means the original default library that contains existing books.
class ActiveLibraryCategoryNotifier extends Notifier<int?> {
  static const prefsKey = 'app.active_library_category_id';
  bool _loaded = false;
  bool _changed = false;

  @override
  int? build() => null;

  Future<void> loadPersisted() async {
    if (_loaded) return;
    _loaded = true;
    final prefs = await SharedPreferences.getInstance();
    if (!_changed) state = prefs.getInt(prefsKey);
  }

  void select(int? id) {
    _changed = true;
    state = id;
    unawaited(_save(id));
  }

  Future<void> _save(int? id) async {
    final prefs = await SharedPreferences.getInstance();
    if (id == null) {
      await prefs.remove(prefsKey);
    } else {
      await prefs.setInt(prefsKey, id);
    }
  }
}

final activeLibraryCategoryProvider =
    NotifierProvider<ActiveLibraryCategoryNotifier, int?>(
      ActiveLibraryCategoryNotifier.new,
    );

String libraryCategoryTitle(Collection category) =>
    libraryCategoryNameFromStoredName(category.name);

// ──────────────── Books ────────────────

/// Provider for the book repository.
final bookRepositoryProvider = Provider<BookRepository>((ref) {
  return BookRepository(ref.watch(databaseProvider));
});

/// Watches linked directory roots and adds newly discovered books without
/// copying their source files into Mekuru's library storage.
final linkedLibraryFolderSyncProvider =
    Provider<LinkedLibraryFolderSyncService>((ref) {
      final service = LinkedLibraryFolderSyncService(
        ref.watch(bookRepositoryProvider),
        ref.watch(collectionRepositoryProvider),
      );
      ref.onDispose(() => unawaited(service.dispose()));
      return service;
    });

/// Reactive stream of all books in the library, sorted by the current sort
/// order.
final booksProvider = StreamProvider<List<Book>>((ref) {
  final sortOrder = ref.watch(librarySortProvider);
  final stream = ref.watch(bookRepositoryProvider).watchAllBooks();
  return stream.map((books) {
    switch (sortOrder) {
      case LibrarySortOrder.dateAdded:
        books.sort((a, b) => b.dateAdded.compareTo(a.dateAdded));
      case LibrarySortOrder.lastRead:
        books.sort((a, b) {
          // Books never opened go to the end.
          if (a.lastReadAt == null && b.lastReadAt == null) return 0;
          if (a.lastReadAt == null) return 1;
          if (b.lastReadAt == null) return -1;
          return b.lastReadAt!.compareTo(a.lastReadAt!);
        });
      case LibrarySortOrder.alphabetical:
        books.sort(
          (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
        );
    }
    return books;
  });
});

/// Every book opened at least once, most recently read first, whatever the
/// library's sort: the Recent tab. Derived from [booksProvider], which the
/// Library tab keeps alive, so the rows are read once.
final recentlyReadBooksProvider = Provider.autoDispose<AsyncValue<List<Book>>>(
  (ref) => ref
      .watch(booksProvider)
      .whenData(
        (books) =>
            books.where((book) => book.lastReadAt != null).toList()
              ..sort((a, b) => b.lastReadAt!.compareTo(a.lastReadAt!)),
      ),
);

/// State for book import progress.
class BookImportState {
  final bool isImporting;
  final double? progress; // null = indeterminate, 0.0–1.0 = determinate

  /// Banner texts, built in the app's language when shown.
  final String Function(AppLocalizations l10n)? error;
  final String Function(AppLocalizations l10n)? successMessage;
  final Book? importedBook;

  /// 1-based index of the file currently importing within a batch.
  /// Only set (along with [batchTotal]) when importing more than one file.
  final int? batchCurrent;
  final int? batchTotal;
  final String? currentFileName;

  const BookImportState({
    this.isImporting = false,
    this.progress,
    this.error,
    this.successMessage,
    this.importedBook,
    this.batchCurrent,
    this.batchTotal,
    this.currentFileName,
  });
}

/// The import banner's line for a file that failed: its name and why, in the
/// user's language without exposing a full path in the banner.
String _describeImportFailure(
  AppLocalizations l10n,
  String filePath,
  Object error,
) => l10n.libraryImportFailedFile(
  file: p.basename(filePath),
  reason: importFailureReason(l10n, error),
);

/// Why an import failed, as a short sentence in the user's language.
String importFailureReason(
  AppLocalizations l10n,
  Object error,
) => switch (error) {
  PdfPasswordException() ||
  RarEncryptedException() => l10n.libraryImportReasonPasswordProtected,
  RarSolidUnsupportedException() => l10n.libraryImportReasonSolidRar,
  // FPDF_ERR_FILE: PDFium could not open the file.
  PdfException(errorCode: 2) => l10n.libraryImportReasonUnreadable,
  PdfException() || FormatException() => l10n.libraryImportReasonDamaged,
  NoPagesException() => l10n.libraryImportReasonNoPages,
  UnsupportedError() => l10n.libraryImportReasonUnsupported,
  // ENOSPC: the copy or the extraction filled the device.
  FileSystemException(osError: OSError(errorCode: 28)) =>
    l10n.localOcrStorageFull,
  FileSystemException(osError: OSError()) => l10n.libraryImportReasonUnreadable,
  _ => l10n.libraryImportReasonUnknown,
};

/// Notifier for managing book import state.
class BookImportNotifier extends Notifier<BookImportState> {
  Timer? _autoDismissTimer;

  @override
  BookImportState build() => const BookImportState();

  void _showSuccess(String Function(AppLocalizations l10n) message, Book book) {
    _autoDismissTimer?.cancel();
    state = BookImportState(successMessage: message, importedBook: book);
    _autoDismissTimer = Timer(const Duration(seconds: 5), clearState);
  }

  /// Import one or more EPUB/TXT, manga archive ('cbz': ZIP or RAR),
  /// PDF ('pdf') or mokuro manifest ('manga') files. Manifests in an
  /// Android SAF folder are 'manga_saf', with the folder's [safTreeUri].
  ///
  /// Individual failures don't abort the batch: remaining files still
  /// import, and a summary error names the files that failed and why.
  /// Returns the number of successfully imported books.
  Future<int> importFiles(
    List<String> filePaths, {
    required String format,
    String? Function(String path)? titleForPath,
    String? safTreeUri,
    String Function(String path)? formatForPath,
    String? Function(String path)? safTreeUriForPath,
    int? Function(String path)? targetLibraryIdForPath,
  }) async {
    if (filePaths.isEmpty) return 0;

    try {
      // Freeze the destination for the whole batch. The library can change as
      // soon as imports finish, but every picked file belongs to the page from
      // which the batch started.
      final requestedLibraryId = ref.read(activeLibraryCategoryProvider);
      var allCollections = <Collection>[];
      try {
        allCollections = await ref.read(collectionsProvider.future);
      } catch (_) {
        // Importing books should remain possible when category lookup fails;
        // in that case they go to the default library.
      }
      final libraryIds = {
        for (final collection in allCollections)
          if (isLibraryCategoryName(collection.name)) collection.id,
      };
      final targetLibraryId =
          requestedLibraryId != null && libraryIds.contains(requestedLibraryId)
              ? requestedLibraryId
              : null;

      final total = filePaths.length;
      final failures = <({String path, Object error})>[];
      Book? lastImported;

      for (var i = 0; i < total; i++) {
        final filePath = filePaths[i];
        void updateProgress(double? fileProgress) {
          state = BookImportState(
            isImporting: true,
            // A single file is indeterminate until it reports progress (EPUB
            // and mokuro manifests never do).
            progress:
                fileProgress == null && total == 1
                    ? null
                    : (i + (fileProgress ?? 0)) / total,
            batchCurrent: total > 1 ? i + 1 : null,
            batchTotal: total > 1 ? total : null,
            currentFileName: p.basename(filePath),
          );
        }

        updateProgress(null);
        final fileFormat = formatForPath?.call(filePath) ?? format;
        final requestedFileLibraryId = targetLibraryIdForPath?.call(filePath);
        final fileTargetLibraryId =
            requestedFileLibraryId != null &&
                    libraryIds.contains(requestedFileLibraryId)
                ? requestedFileLibraryId
                : targetLibraryId;
        try {
          final book = await importOne(
            filePath,
            format: fileFormat,
            title: titleForPath?.call(filePath),
            safTreeUri: safTreeUriForPath?.call(filePath) ?? safTreeUri,
            targetLibraryId: fileTargetLibraryId,
            useActiveLibrary: false,
            onProgress: updateProgress,
          );
          lastImported = book;
        } catch (e, st) {
          failures.add((path: filePath, error: e));
        }
      }

      final succeeded = total - failures.length;
      if (failures.isEmpty) {
        final book = lastImported!;
        _showSuccess(
          (l10n) =>
              total == 1
                  ? l10n.serverBrowseAddedToLibrary(title: book.title)
                  : l10n.libraryImportedBooks(count: total),
          book,
        );
      } else {
        state = BookImportState(
          error:
              (l10n) => [
                if (total > 1)
                  l10n.libraryImportPartial(succeeded: succeeded, total: total),
                for (final failure in failures)
                  _describeImportFailure(l10n, failure.path, failure.error),
              ].join('\n'),
        );
      }
      return succeeded;
    } catch (error, stackTrace) {
      state = BookImportState(
        error: (l10n) => _describeImportFailure(l10n, filePaths.first, error),
      );
      return 0;
    } finally {
      if (state.isImporting) state = const BookImportState();
    }
  }

  /// One file through the import pipeline: the repository import (a PDF
  /// that turns out scanned explains itself) and pending backup data.
  /// [title] names a PDF (free-book downloads); other files
  /// carry their own. [sourceId] marks a downloaded free book (EPUB or PDF),
  /// before the scanned-PDF notice can offer OCR, which reads it.
  /// [safTreeUri] is the SAF folder of a 'manga_saf' manifest. Throws on
  /// failure; does not touch [state].
  Future<Book> importOne(
    String filePath, {
    required String format,
    String? title,
    String? sourceId,
    String? safTreeUri,
    int? targetLibraryId,
    bool useActiveLibrary = true,
    void Function(double progress)? onProgress,
  }) async {
    final repo = ref.read(bookRepositoryProvider);
    final book = await runOperation(
      'book.import_duration_ms',
      action:
          () => switch (format) {
            'cbz' => repo.importCbz(filePath, onProgress: onProgress).then((
              cbz,
            ) {
              // An archive with a .mokuro brought its text along.
              if (!cbz.hasOcr) {
                announce((l10n) => l10n.libraryImportedWithoutOcrMessage);
              }
              return cbz.book;
            }),
            'manga_folder' => repo
                .importMangaFolder(filePath, onProgress: onProgress)
                .then((folder) {
                  if (!folder.hasOcr) {
                    announce((l10n) => l10n.libraryImportedWithoutOcrMessage);
                  }
                  return folder.book;
                }),
            'pdf' => repo
                .importPdf(
                  filePath,
                  title: title,
                  sourceId: sourceId,
                  onProgress: onProgress,
                )
                .then(explainIfScanned),
            'txt' => repo.importText(filePath),
            'kindle' => _importKindleFile(repo, filePath, sourceId),
            'audio' => repo
                .addExternalLinkedAudioBook(
                  filePath,
                  title: title,
                  returnExisting: true,
                )
                .then((book) {
                  if (book == null) {
                    throw UnsupportedError(
                      'This audiobook file is unavailable.',
                    );
                  }
                  return book;
                }),
            'manga' || 'manga_saf' => repo.importMangaFromFile(
              filePath,
              safTreeUri: safTreeUri,
              // A SAF manifest's path is synthetic: '/saf/<name in the tree>'.
              safSelectedFileRelativePath:
                  safTreeUri == null ? null : p.posix.basename(filePath),
            ),
            _ => repo.importEpub(filePath, sourceId: sourceId),
          },
      attributes: {'format': format},
    );
    await applyPendingBackupData(book);
    // Keep books imported from every entry point (including free books) in
    // the selected library. A multi-file batch passes its initial page here
    // so swiping during an import cannot split that batch across libraries.
    await ref
        .read(collectionRepositoryProvider)
        .assignBooksToLibrary(
          bookIds: {book.id},
          targetLibraryId:
              useActiveLibrary
                  ? ref.read(activeLibraryCategoryProvider)
                  : targetLibraryId,
        );
    return book;
  }

  Future<Book> _importKindleFile(
    BookRepository repo,
    String sourcePath,
    String? sourceId,
  ) async {
    final temporaryEpub = await convertKindleFileToTemporaryEpub(sourcePath);
    try {
      return await repo.importEpub(temporaryEpub, sourceId: sourceId);
    } finally {
      try {
        await File(temporaryEpub).delete();
      } catch (_) {
        // Temporary conversion output can be cleaned by the OS later.
      }
    }
  }

  /// Check for pending backup data matching this book and apply it.
  Future<void> applyPendingBackupData(Book book) async {
    try {
      final pendingRepo = ref.read(pendingBookDataRepositoryProvider);
      final matchService = ref.read(bookMatchServiceProvider);
      final hashKey = await matchService.generateHashKeyForPath(
        book.filePath,
        book.bookType,
      );

      PendingBookData? pending;
      if (hashKey != null) {
        pending = await pendingRepo.findByBookKey(hashKey);
      }

      // Backward compatibility with old title-based backup keys.
      pending ??= await pendingRepo.findByBookKey(
        matchService.generateKey(book.title, book.bookType),
      );

      if (pending != null) {
        final restoreService = ref.read(restoreServiceProvider);
        final entry = BackupSerializer.decodeBookEntry(pending.dataJson);
        await restoreService.applyBookData(book.id, entry);
        await pendingRepo.deleteById(pending.id);
        debugPrint('[Backup] Applied pending data for "${book.title}"');
      }
    } catch (e, st) {
      // Don't let pending data errors block import
      debugPrint('[Backup] Failed to apply pending data: $e');
    }
  }

  void clearState() {
    _autoDismissTimer?.cancel();
    state = const BookImportState();
  }

  Future<void> deleteBook(int bookId) async {
    try {
      final repo = ref.read(bookRepositoryProvider);
      final book = await repo.getBookById(bookId);
      await repo.deleteBook(bookId);
      if (book != null) {}
    } catch (e, st) {
      state = BookImportState(
        error: (l10n) => l10n.commonErrorWithDetails(details: '$e'),
      );
    }
  }
}

final bookImportProvider =
    NotifierProvider<BookImportNotifier, BookImportState>(
      BookImportNotifier.new,
    );
