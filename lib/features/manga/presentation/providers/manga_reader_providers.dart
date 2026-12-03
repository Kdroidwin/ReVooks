import 'dart:io';
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mekuru/core/platform/android_saf_service.dart';
import 'package:mekuru/features/manga/data/services/cbz_parser.dart';
import 'package:mekuru/features/manga/data/services/manga_cache_store.dart';
import 'package:mekuru/features/library/presentation/providers/library_providers.dart';
import 'package:mekuru/features/manga/data/models/mokuro_models.dart';
import 'package:mekuru/features/manga/data/services/manga_lookup_override_storage.dart';
import 'package:mekuru/features/manga/data/services/manga_word_lookup_resolver.dart';
import 'package:mekuru/features/manga/data/services/mokuro_word_segmenter.dart';
import 'package:mekuru/features/manga/data/services/pdf_pages.dart';
import 'package:mekuru/features/reader/presentation/providers/reader_providers.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Loads and caches the mokuro page data for a manga book.
///
/// The [bookId] is used to look up the book's `filePath` (cache directory),
/// then reads `pages_cache.json` to get all page/block/word data.
///
/// autoDispose: the reader's build keeps it alive while open; closing the
/// reader releases the parsed book graph instead of retaining every opened
/// manga for the app's lifetime. Reopening re-reads pages_cache.json.
final mangaPagesProvider = FutureProvider.autoDispose.family<MokuroBook, int>((
  ref,
  bookId,
) async {
  final bookRepo = ref.read(bookRepositoryProvider);
  final book = await bookRepo.getBookById(bookId);
  if (book == null) throw Exception('Book not found');

  final cacheFile = File(p.join(book.filePath, 'pages_cache.json'));
  if (!await cacheFile.exists()) {
    throw Exception('Pages cache not found. Try re-importing this manga.');
  }
  final content = await cacheFile.readAsString();
  var mokuroBook = await decodeMangaCache(content);

  // Self-heal caches with missing word boxes (legacy/partial OCR), broken
  // ones (segmented while MeCab was still initializing), or ones segmented
  // with a different dictionary than tap-time lookups tokenize with (the
  // OCR worker stays on IPADIC while this session may have upgraded to
  // UniDic-lite), so overlays stay available and consistent after restarts.
  // The decision — including when to wait for MeCab init or for a pending
  // dictionary upgrade — lives in MokuroWordSegmenter.needsResegmentation.
  if (await MokuroWordSegmenter.needsResegmentation(mokuroBook.pages)) {
    // The cache JSON comes back already encoded by the worker isolate — for
    // a long volume that's a multi-MB string build kept off the UI isolate.
    final (
      book: updated,
      cacheJson: updatedJson,
    ) = await MokuroWordSegmenter.segmentBookInBackground(
      mokuroBook,
      onlyStale: true,
    );
    // Only rewrite the cache when re-segmentation actually changed it (null
    // means MeCab was unavailable and nothing did), so a block that trips
    // the repair heuristic but re-segments identically can never cause a
    // rewrite-on-every-open loop.
    if (updatedJson != null && updatedJson != content) {
      final merged = await MangaCacheStore.merge(
        cacheFile,
        before: content,
        after: updatedJson,
      );
      mokuroBook = await decodeMangaCache(merged);
    } else {
      mokuroBook = updated;
    }
  }

  final linkedPdfPath = mokuroBook.linkedPdfFilePath;
  if (linkedPdfPath != null) {
    if (!await File(linkedPdfPath).exists()) {
      throw FileSystemException(
        'The linked PDF is no longer available. Re-add its folder.',
        linkedPdfPath,
      );
    }
    await LinkedPdfPageSource.acquire(linkedPdfPath);
    ref.onDispose(() => unawaited(LinkedPdfPageSource.release(linkedPdfPath)));
    return mokuroBook;
  }

  final archiveRelativePath = mokuroBook.safArchiveRelativePath;
  final linkedArchiveFilePath = mokuroBook.linkedArchiveFilePath;
  final treeUri = mokuroBook.safTreeUri;
  if (linkedArchiveFilePath != null) {
    if (!await File(linkedArchiveFilePath).exists()) {
      throw FileSystemException(
        'The linked archive is no longer available. Re-add its folder.',
        linkedArchiveFilePath,
      );
    }
    // Read each page from the original ZIP/RAR when it is displayed. Do not
    // unpack the archive into the app cache while the reader is open.
    return mokuroBook;
  }

  if (archiveRelativePath != null && treeUri != null) {
    final temporary = await getTemporaryDirectory();
    final stagingDir = Directory(
      p.join(
        temporary.path,
        'saf_archive_reader_${book.id}_${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    ref.onDispose(() => unawaited(_deleteTemporaryDirectory(stagingDir)));
    await stagingDir.create(recursive: true);
    late final String archivePath;
    if (linkedArchiveFilePath != null) {
      if (!await File(linkedArchiveFilePath).exists()) {
        throw FileSystemException(
          'The linked archive is no longer available. Re-add its folder.',
          linkedArchiveFilePath,
        );
      }
      archivePath = linkedArchiveFilePath;
    } else {
      final uri = await AndroidSafService.getDocumentUriInTree(
        treeUri,
        archiveRelativePath,
      );
      if (uri == null) {
        throw FileSystemException(
          'The linked archive is no longer available. Re-add its folder.',
          archiveRelativePath,
        );
      }
      final stagedArchive = File(
        p.join(stagingDir.path, p.posix.basename(archiveRelativePath)),
      );
      await AndroidSafService.copyUriToFile(uri, stagedArchive.path);
      archivePath = stagedArchive.path;
    }
    final metadata = await CbzParser.extract(
      archivePath,
      p.join(stagingDir.path, 'extracted'),
    );
    final extractedNameByArchivePath = {
      for (final entry in metadata.archivePaths.entries) entry.value: entry.key,
    };
    final pages = [
      for (final page in mokuroBook.pages)
        page.copyWith(
          imageFileName:
              extractedNameByArchivePath[page.imageFileName] ??
              page.imageFileName,
          imgWidth:
              metadata
                  .dimensionsOf(
                    extractedNameByArchivePath[page.imageFileName] ??
                        page.imageFileName,
                  )
                  ?.width ??
              page.imgWidth,
          imgHeight:
              metadata
                  .dimensionsOf(
                    extractedNameByArchivePath[page.imageFileName] ??
                        page.imageFileName,
                  )
                  ?.height ??
              page.imgHeight,
        ),
    ];
    mokuroBook = mokuroBook.copyWith(
      imageDirPath: metadata.imageDirPath,
      pages: pages,
    );
  }

  return mokuroBook;
});

Future<void> _deleteTemporaryDirectory(Directory directory) async {
  try {
    if (await directory.exists()) await directory.delete(recursive: true);
  } catch (_) {
    // SAF-backed reader files live only in cache and can be purged later.
  }
}

/// Whether the debug word-overlay boxes are drawn in the manga reader.
/// Session-only by design — resets on every app launch.
class MangaDebugWordOverlayNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void setEnabled(bool value) => state = value;
}

final mangaDebugWordOverlayProvider =
    NotifierProvider<MangaDebugWordOverlayNotifier, bool>(
      MangaDebugWordOverlayNotifier.new,
    );

final mangaLookupOverrideStorageProvider = Provider<MangaLookupOverrideStorage>(
  (ref) {
    return MangaLookupOverrideStorage();
  },
);

final mangaWordLookupResolverProvider = Provider<MangaWordLookupResolver>((
  ref,
) {
  final mecab = ref.watch(mecabServiceProvider);
  final compoundResolver = ref.watch(compoundWordResolverProvider);
  return MangaWordLookupResolver(
    identifyWordWithContext: mecab.identifyWordWithContext,
    resolveCompoundWord: compoundResolver.resolve,
  );
});
