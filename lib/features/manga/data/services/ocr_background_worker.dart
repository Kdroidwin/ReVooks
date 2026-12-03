import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:local_manga_ocr/local_manga_ocr.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';

import '../../../../core/platform/android_saf_service.dart';
import '../../../../core/services/background_work.dart';
import '../../../../core/services/server_http_client.dart';
import '../../../../core/utils/atomic_file.dart';
import '../../../sync/data/services/server_download_work.dart';
import '../../data/models/mokuro_models.dart';
import '../../../settings/data/services/ocr_server_config.dart'
    as ocr_server_config;
import '../../../reader/data/services/gemma_translation.dart';
import '../../../word_audio/data/services/word_audio_pack.dart';
import '../../../reader/data/services/mecab_service.dart';
import 'manga_cache_store.dart';
import 'manga_ocr_client.dart';
import 'vision_page_ocr.dart';
import 'mokuro_segmentation_repair.dart';
import 'mokuro_word_segmenter.dart';
import 'pdf_pages.dart';
import 'ocr_failure.dart';
import 'ocr_page_selection.dart';

/// WorkManager task name for OCR processing.
const ocrTaskName = 'mekuru_ocr_processing';

/// Unique task tag prefix combined with bookId for cancellation.
const ocrTaskTagPrefix = 'ocr_';

/// SharedPreferences key prefix for OCR progress per book.
const ocrProgressKeyPrefix = 'ocr.progress.';

/// SharedPreferences key prefix for legacy active OCR jobs.
const ocrActiveJobKeyPrefix = 'ocr.job.';

/// SharedPreferences key prefix for requested OCR stop actions per book.
const ocrStopRequestKeyPrefix = 'ocr.stop.';

/// SharedPreferences key for the OCR server URL.
const ocrServerUrlKey = 'app.ocr_server_url';

/// SharedPreferences key for the custom OCR server's "accept self-signed
/// certificate" switch (mirrors AppSettingsStorage's key).
const ocrServerAllowSelfSignedKey = 'app.ocr_server_allow_self_signed';

/// HTTP client for the OCR server at [serverUrl]: the default client unless
/// the user accepts a self-signed certificate from their custom server. The
/// built-in server always gets full certificate validation.
http.Client ocrServerHttpClientFromPrefs(
  SharedPreferences prefs,
  String serverUrl,
) {
  final allowSelfSigned =
      !ocr_server_config.isBuiltInOcrServerUrl(serverUrl) &&
      (prefs.getBool(ocrServerAllowSelfSignedKey) ?? false);
  return serverHttpClient(serverUrl, allowSelfSigned: allowSelfSigned);
}

/// Default OCR server URL (Modal deployment).
const defaultOcrServerUrl = ocr_server_config.defaultOcrServerUrl;

/// Stop processing after this many consecutive page failures.
/// The OCR client already retries each page 3 times internally, so
/// consecutive failures at this level indicate a persistent problem.
const _maxConsecutiveFailures = 3;

/// OCR processing status values.
abstract class OcrStatus {
  static const running = 'running';
  static const completed = 'completed';
  static const cancelled = 'cancelled';
  static const failed = 'failed';
  static const idle = 'idle';
}

abstract class OcrStopRequest {
  static const paused = 'paused';
  static const deleted = 'deleted';
}

enum OcrTaskExecutionMode { workmanager, foreground }

/// Progress data stored in SharedPreferences as JSON.
class OcrProgress {
  final int completed;
  final int total;
  final String status;
  final double? avgSecondsPerPage;
  final String? errorMessage;

  const OcrProgress({
    required this.completed,
    required this.total,
    required this.status,
    this.avgSecondsPerPage,
    this.errorMessage,
  });

  String toJson() => json.encode({
    'completed': completed,
    'total': total,
    'status': status,
    if (avgSecondsPerPage != null) 'avgSecondsPerPage': avgSecondsPerPage,
    if (errorMessage != null) 'errorMessage': errorMessage,
  });

  factory OcrProgress.fromJson(String jsonStr) {
    final data = json.decode(jsonStr) as Map<String, dynamic>;
    return OcrProgress(
      completed: data['completed'] as int,
      total: data['total'] as int,
      status: data['status'] as String,
      avgSecondsPerPage: (data['avgSecondsPerPage'] as num?)?.toDouble(),
      errorMessage: data['errorMessage'] as String?,
    );
  }

  static OcrProgress? load(SharedPreferences prefs, int bookId) {
    final value = prefs.getString('$ocrProgressKeyPrefix$bookId');
    if (value == null) return null;
    try {
      return OcrProgress.fromJson(value);
    } catch (_) {
      return null;
    }
  }

  static Future<void> save(
    SharedPreferences prefs,
    int bookId,
    OcrProgress progress,
  ) async {
    await prefs.setString('$ocrProgressKeyPrefix$bookId', progress.toJson());
  }

  static Future<void> clear(SharedPreferences prefs, int bookId) async {
    await prefs.remove('$ocrProgressKeyPrefix$bookId');
  }
}

/// Top-level callback dispatcher for WorkManager: remote OCR scans, server
/// book downloads (see `server_download_work.dart`) and the Gemma model
/// download (`runGemmaDownloadWork`). Must be a top-level function (not a
/// method or closure); its name is what queued jobs look up, so keep it.
@pragma('vm:entry-point')
void ocrWorkerCallbackDispatcher() {
  Workmanager().executeTask((taskName, inputData) async {
    if (taskName == serverDownloadTaskName && inputData != null) {
      try {
        return await runServerDownloadWork(inputData);
      } catch (e, st) {
        // runServerDownloadWork records its own failures; this is a bug.
        // Give up rather than retry it forever; the app reports the job as
        // interrupted.
        return true;
      }
    }
    if (taskName == gemmaDownloadTaskName && inputData != null) {
      return _runModelDownloadTask(
        () => runGemmaDownloadWork(inputData),
      );
    }
    if (taskName == wordAudioPackTaskName && inputData != null) {
      return _runModelDownloadTask(
        () => runWordAudioPackWork(inputData),
      );
    }
    if (taskName != ocrTaskName || inputData == null) return true;

    try {
      return await _processOcrTask(inputData);
    } catch (e, st) {
      try {
        final prefs = await SharedPreferences.getInstance();
        final bookId = inputData['bookId'] as int;
        await OcrProgress.save(
          prefs,
          bookId,
          OcrProgress(
            completed: 0,
            total: 0,
            status: OcrStatus.failed,
            errorMessage: ocrErrorCode(e),
          ),
        );
      } catch (progressError) {
        // Last-resort handler — can't even save failure state.
        debugPrint(
          '[OCR_WORKER] failed to save error progress: $progressError',
        );
      }
      return false;
    }
  });
}

/// A model download's worker records its own failures, so what escapes is a
/// bug. Gives up rather than retry it forever; the app reports it interrupted.
Future<bool> _runModelDownloadTask(
  Future<bool> Function() work,
) async {
  try {
    return await work();
  } catch (_) {
    return true;
  }
}

/// Claims the per-book job lease for a remote run, or returns null when the
/// plugin is unavailable or nothing needs OCR.
Future<String?> _claimRemoteLease({
  required int bookId,
  required String cachePath,
  List<int>? selectedPages,
  required bool replace,
}) async {
  if (!LocalMangaOcr.available) return null;
  final book = await MangaCacheStore.read(cachePath);
  final targets =
      selectedPages ??
      selectOcrPages(
        book,
        policy: replace
            ? OcrExistingPolicy.replace
            : OcrExistingPolicy.missingOnly,
      );
  if (targets.isEmpty) return null;
  final lease = await LocalMangaOcr.channel
      .invokeMapMethod<String, dynamic>('claimRemote', {
        'bookId': bookId,
        'title': book.title,
        'cachePath': cachePath,
        'pages': targets,
        'replace': replace,
      });
  return lease!['id'] as String;
}

/// The actual OCR processing logic run by WorkManager.
Future<bool> _processOcrTask(Map<String, dynamic> inputData) async {
  final leaseId =
      inputData['leaseId'] as String? ??
      await _claimRemoteLease(
        bookId: inputData['bookId'] as int,
        cachePath: inputData['cacheFilePath'] as String,
        selectedPages: (inputData['selectedPages'] as List?)?.cast<int>(),
        replace: inputData['replace'] == true,
      );
  try {
    var selectedPages = (inputData['selectedPages'] as List?)?.cast<int>();
    if (LocalMangaOcr.available && leaseId != null) {
      final lease = await LocalMangaOcr.channel
          .invokeMapMethod<String, dynamic>('ensureRemoteLease', {
            'id': leaseId,
          });
      final done = lease!['outcomes'] as Map? ?? const {};
      selectedPages = (lease['pages'] as List)
          .cast<int>()
          .where((index) => done[index.toString()] != 'done')
          .toList();
    }
    return await _processRemoteOcrTask({
      ...inputData,
      'leaseId': leaseId,
      'selectedPages': selectedPages,
    });
  } finally {
    if (LocalMangaOcr.available && leaseId != null) {
      await LocalMangaOcr.channel.invokeMethod('releaseRemote', {
        'id': leaseId,
      });
    }
  }
}

Future<bool> _processRemoteOcrTask(Map<String, dynamic> inputData) async {
  final jobStopwatch = Stopwatch()..start();
  final bookId = inputData['bookId'] as int;
  final cacheFilePath = inputData['cacheFilePath'] as String;
  final imageDir = inputData['imageDir'] as String;
  final prefs = await SharedPreferences.getInstance();
  final initialStopRequest = await _loadOcrStopRequest(
    prefs,
    bookId,
    reload: true,
  );
  if (initialStopRequest != null) {
    if (initialStopRequest == OcrStopRequest.deleted) {
      await _saveIdleOcrProgress(prefs, bookId);
    }
    return true;
  }
  // iOS on-device OCR: the same page loop, with Apple Vision in place of a
  // server, so none of the server and sign-in setup below applies.
  final onDevice = inputData['onDevice'] == true;
  final serverUrl = ocr_server_config.normalizeOcrServerUrl(
    prefs.getString(ocrServerUrlKey) ?? defaultOcrServerUrl,
  );
  final usesRemovedBuiltInServer =
      !onDevice && ocr_server_config.isBuiltInOcrServerUrl(serverUrl);
  final customBearerKey = onDevice || usesRemovedBuiltInServer
      ? null
      : await ocr_server_config.ocrCustomServerSecretStore.load();
  const String? effectiveJobId = null;

  if (!onDevice && (serverUrl.isEmpty || usesRemovedBuiltInServer)) {
    await OcrProgress.save(
      prefs,
      bookId,
      OcrProgress(
        completed: 0,
        total: 0,
        status: OcrStatus.failed,
        errorMessage: OcrFailure.serverUrlMissing.code(),
      ),
    );
    await _clearActiveOcrJob(bookId);
    return false;
  }

  if (!onDevice &&
      !usesRemovedBuiltInServer &&
      ocr_server_config.validateOcrServerUrl(serverUrl) != null) {
    await OcrProgress.save(
      prefs,
      bookId,
      OcrProgress(
        completed: 0,
        total: 0,
        status: OcrStatus.failed,
        errorMessage: OcrFailure.serverUrlInvalid.code(),
      ),
    );
    await _clearActiveOcrJob(bookId);
    return false;
  }

  if (!onDevice && !usesRemovedBuiltInServer && customBearerKey == null) {
    await OcrProgress.save(
      prefs,
      bookId,
      OcrProgress(
        completed: 0,
        total: 0,
        status: OcrStatus.failed,
        errorMessage: OcrFailure.keyMissing.code(),
      ),
    );
    await _clearActiveOcrJob(bookId);
    return false;
  }

  // The OCR worker only needs word segmentation, which IPADIC provides.
  // Skip the heavy UniDic-lite upgrade so this background isolate never
  // loads the ~260 MB enhanced dictionary. This is the worker's one init
  // attempt: per-page segmentation checks isInitialized instead of retrying.
  final mecabReady = await MecabService.instance.ensureInitialized(
  );
  if (!mecabReady) {
    debugPrint('[OCR_WORKER] MeCab init failed (word segmentation skipped)');
  }

  final bearerToken = customBearerKey;
  final ocrClient = onDevice
      ? null
      : MangaOcrClient(
          serverUrl: serverUrl,
          getBearerToken: () => bearerToken!,
          httpClient: ocrServerHttpClientFromPrefs(prefs, serverUrl),
        );
  final ndlModelDir = inputData['ndlModelDir'] as String?;
  final processPage =
      ocrClient?.processPage ??
      (Uint8List bytes, String name, {String? jobId, int? pageIndex}) =>
          recognizePageWithVision(
            bytes,
            name,
            jobId: jobId,
            pageIndex: pageIndex,
            ndlModelDir: ndlModelDir,
          );
  Future<void> finalizeIfNeeded(String _) => _clearActiveOcrJob(bookId);

  PdfPages? linkedPdf;
  try {
    final cacheFile = File(cacheFilePath);
    if (!cacheFile.existsSync()) {
      await finalizeIfNeeded(OcrStatus.failed);
      return false;
    }

    final cacheJson =
        json.decode(await cacheFile.readAsString()) as Map<String, dynamic>;
    final mokuroBook = MokuroBook.fromJson(cacheJson);
    final linkedPdfPath = mokuroBook.linkedPdfFilePath;
    if (linkedPdfPath != null) {
      if (!await File(linkedPdfPath).exists()) {
        throw FileSystemException(
          'The linked PDF is no longer available.',
          linkedPdfPath,
        );
      }
      linkedPdf = await PdfPages.open(linkedPdfPath);
    }

    final pagesToProcess = <int>[];
    final selected = (inputData['selectedPages'] as List?)?.cast<int>();
    for (var i = 0; i < mokuroBook.pages.length; i++) {
      if ((selected == null || selected.contains(i)) &&
          (inputData['replace'] == true ||
              _pageNeedsOcr(mokuroBook, mokuroBook.pages[i]))) {
        pagesToProcess.add(i);
      }
    }

    final total = mokuroBook.pages.length;
    final startingCompleted = total - pagesToProcess.length;
    var completed = 0;
    final stopwatch = Stopwatch()..start();
    var activeMs = 0;
    var lastPageMark = 0;
    final updatedPages = List<MokuroPage>.from(mokuroBook.pages);
    var consecutiveFailures = 0;
    var anyPageSucceeded = false;

    Future<String?> loadStopRequest() =>
        _loadOcrStopRequest(prefs, bookId, reload: true);

    Future<bool> handleStopRequest({
      required String? stopRequest,
      required List<MokuroPage> pagesToKeep,
    }) async {
      if (stopRequest == null) {
        return false;
      }

      if (stopRequest == OcrStopRequest.deleted) {
        await _saveIdleOcrProgress(prefs, bookId);
      } else {
        await OcrProgress.save(
          prefs,
          bookId,
          OcrProgress(
            completed: startingCompleted + completed,
            total: total,
            status: OcrStatus.cancelled,
          ),
        );
        await _saveCache(cacheFile, mokuroBook, pagesToKeep);
      }

      await finalizeIfNeeded(OcrStatus.cancelled);
      return true;
    }

    if (pagesToProcess.isEmpty) {
      if (await handleStopRequest(
        stopRequest: await loadStopRequest(),
        pagesToKeep: mokuroBook.pages,
      )) {
        return true;
      }

      if (pagesNeedWordSegmentation(mokuroBook.pages)) {
        final segmentedPages = await _segmentPagesForLookup(mokuroBook.pages);
        if (await handleStopRequest(
          stopRequest: await loadStopRequest(),
          pagesToKeep: segmentedPages,
        )) {
          return true;
        }
        await _saveCache(
          cacheFile,
          mokuroBook,
          segmentedPages,
          ocrCompletedOverride: true,
        );
        if (await handleStopRequest(
          stopRequest: await loadStopRequest(),
          pagesToKeep: segmentedPages,
        )) {
          return true;
        }
      } else if (!mokuroBook.ocrCompleted) {
        await _saveCache(
          cacheFile,
          mokuroBook,
          mokuroBook.pages,
          ocrCompletedOverride: true,
        );
      }
      await OcrProgress.save(
        prefs,
        bookId,
        OcrProgress(
          completed: mokuroBook.pages.length,
          total: mokuroBook.pages.length,
          status: OcrStatus.completed,
        ),
      );
      await finalizeIfNeeded(OcrStatus.completed);
      return true;
    }

    // Called once per finished page.
    Future<void> saveRunningProgress() async {
      final now = stopwatch.elapsedMilliseconds;
      activeMs += activePageMillis(
        pageMs: now - lastPageMark,
        activeMsBefore: activeMs,
        pagesBefore: completed - 1,
        suspends: defaultTargetPlatform == TargetPlatform.iOS,
      );
      lastPageMark = now;
      final avgSeconds = completed > 0 ? activeMs / 1000.0 / completed : null;

      await OcrProgress.save(
        prefs,
        bookId,
        OcrProgress(
          completed: startingCompleted + completed,
          total: total,
          status: OcrStatus.running,
          avgSecondsPerPage: avgSeconds,
        ),
      );
      if (total > 0) {
        BackgroundWork.instance.progress(
          'ocr:$bookId',
          (startingCompleted + completed) / total,
        );
      }
    }

    Future<bool> failWithError(String errorMessage, Object error) async {
      await OcrProgress.save(
        prefs,
        bookId,
        OcrProgress(
          completed: startingCompleted + completed,
          total: total,
          status: OcrStatus.failed,
          errorMessage: errorMessage,
        ),
      );
      await _saveCache(cacheFile, mokuroBook, updatedPages);
      await finalizeIfNeeded(OcrStatus.failed);
      return false;
    }

    await OcrProgress.save(
      prefs,
      bookId,
      OcrProgress(
        completed: startingCompleted,
        total: total,
        status: OcrStatus.running,
      ),
    );

    for (final pageIndex in pagesToProcess) {
      if (await handleStopRequest(
        stopRequest: await loadStopRequest(),
        pagesToKeep: updatedPages,
      )) {
        return true;
      }

      final page = mokuroBook.pages[pageIndex];
      final imageBytes = await _readOcrPageImageBytes(
        mokuroBook: mokuroBook,
        page: page,
        imageDir: imageDir,
        linkedPdf: linkedPdf,
      );
      if (await handleStopRequest(
        stopRequest: await loadStopRequest(),
        pagesToKeep: updatedPages,
      )) {
        return true;
      }
      if (imageBytes == null) {
        consecutiveFailures++;
        if (!anyPageSucceeded ||
            consecutiveFailures >= _maxConsecutiveFailures) {
          return await failWithError(
            _describeMissingPageImage(
              mokuroBook: mokuroBook,
              page: page,
              imageDir: imageDir,
            ),
            const FileSystemException('page image unreadable'),
          );
        }
        completed++;
        await saveRunningProgress();
        continue;
      }

      try {
        final result = await processPage(
          imageBytes,
          page.imageFileName,
          jobId: effectiveJobId,
          pageIndex: effectiveJobId == null ? null : pageIndex,
        );

        final ocrPage = page.copyWith(
          blocks: result.blocks,
          ocr: {
            'completed': true,
            'source': onDevice ? 'vision' : 'remote',
            'modelVersion': onDevice ? 'apple-vision' : 'remote',
            'revision': (page.ocr?['revision'] as int? ?? 0) + 1,
            if (inputData['leaseId'] != null) 'jobId': inputData['leaseId'],
          },
        );
        updatedPages[pageIndex] = await _segmentSinglePageForLookup(ocrPage);
        if (LocalMangaOcr.available && inputData['leaseId'] != null) {
          await LocalMangaOcr.channel.invokeMethod('commitRemote', {
            'id': inputData['leaseId'],
            'index': pageIndex,
            'blocks': updatedPages[pageIndex].blocks
                .map((b) => b.toJson())
                .toList(),
          });
        } else {
          await _saveCache(cacheFile, mokuroBook, updatedPages);
        }
        completed++;
        consecutiveFailures = 0;
        anyPageSucceeded = true;

        if (await handleStopRequest(
          stopRequest: await loadStopRequest(),
          pagesToKeep: updatedPages,
        )) {
          return true;
        }
        await saveRunningProgress();
      } on OcrServerException catch (e) {
        if (await handleStopRequest(
          stopRequest: await loadStopRequest(),
          pagesToKeep: updatedPages,
        )) {
          return true;
        }
        if (e.statusCode == 401) {
          return await failWithError(OcrFailure.authFailed.code(), e);
        }
        consecutiveFailures++;
        if (!anyPageSucceeded ||
            consecutiveFailures >= _maxConsecutiveFailures) {
          return await failWithError(ocrErrorCode(e), e);
        }
        completed++;
        await saveRunningProgress();
      } catch (e) {
        if (await handleStopRequest(
          stopRequest: await loadStopRequest(),
          pagesToKeep: updatedPages,
        )) {
          return true;
        }
        consecutiveFailures++;
        if (!anyPageSucceeded ||
            consecutiveFailures >= _maxConsecutiveFailures) {
          return await failWithError(ocrErrorCode(e), e);
        }
        completed++;
        await saveRunningProgress();
      }
    }

    final pagesToSave = pagesNeedWordSegmentation(updatedPages)
        ? await _segmentPagesForLookup(updatedPages)
        : updatedPages;

    if (await handleStopRequest(
      stopRequest: await loadStopRequest(),
      pagesToKeep: pagesToSave,
    )) {
      return true;
    }

    await _saveCache(
      cacheFile,
      mokuroBook,
      pagesToSave,
      ocrSourceOverride: onDevice ? 'on_device' : 'custom_ocr',
      ocrCompletedOverride: updatedPages.every(
        (page) => page.hasOcr(mokuroBook),
      ),
    );
    if (await handleStopRequest(
      stopRequest: await loadStopRequest(),
      pagesToKeep: pagesToSave,
    )) {
      return true;
    }
    await OcrProgress.save(
      prefs,
      bookId,
      OcrProgress(completed: total, total: total, status: OcrStatus.completed),
    );
    await finalizeIfNeeded(OcrStatus.completed);
    return true;
  } catch (e) {
    await finalizeIfNeeded(OcrStatus.failed);
    rethrow;
  } finally {
    await linkedPdf?.close();
    ocrClient?.dispose();
  }
}

bool _pageNeedsOcr(MokuroBook book, MokuroPage page) {
  return !page.hasOcr(book);
}

Future<List<MokuroPage>> _segmentPagesForLookup(List<MokuroPage> pages) async {
  final segmentedPages = <MokuroPage>[];

  for (final page in pages) {
    if (!pageNeedsWordSegmentation(page)) {
      segmentedPages.add(page);
      continue;
    }

    try {
      segmentedPages.add(await _segmentSinglePageForLookup(page));
    } catch (_) {
      segmentedPages.add(page);
    }
  }

  return segmentedPages;
}

Future<MokuroPage> _segmentSinglePageForLookup(MokuroPage page) async {
  // The worker attempts MeCab init once at startup; if that failed, return
  // the page unchanged instead of re-attempting (and re-failing) the full
  // init for every page. The reader's self-heal repairs missing words later.
  if (!MecabService.instance.isInitialized) return page;
  final segmented = await MokuroWordSegmenter.segmentAllPages([page]);
  return segmented.first;
}

/// Write updated pages back to the cache file.
Future<void> _saveCache(
  File cacheFile,
  MokuroBook originalBook,
  List<MokuroPage> updatedPages, {
  String? ocrSourceOverride,
  bool? ocrCompletedOverride,
}) async {
  final updated = originalBook.copyWith(
    ocrSource: ocrSourceOverride ?? originalBook.ocrSource,
    ocrCompleted: ocrCompletedOverride,
    pages: updatedPages,
  );
  // Atomic write: the WorkManager process can be killed mid-write, and a
  // truncated cache would corrupt already-completed OCR results.
  if (LocalMangaOcr.available) {
    await MangaCacheStore.merge(
      cacheFile,
      before: json.encode(originalBook.toJson()),
      after: json.encode(updated.toJson()),
    );
  } else {
    await writeStringAtomic(cacheFile, json.encode(updated.toJson()));
  }
}

Future<void> _storeActiveOcrJob(int bookId, String jobId) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString('$ocrActiveJobKeyPrefix$bookId', jobId);
}

Future<void> _clearActiveOcrJob(int bookId) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.remove('$ocrActiveJobKeyPrefix$bookId');
}

Future<void> _setOcrStopRequest(int bookId, String stopRequest) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString('$ocrStopRequestKeyPrefix$bookId', stopRequest);
}

Future<void> _clearOcrStopRequest(int bookId) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.remove('$ocrStopRequestKeyPrefix$bookId');
}

@visibleForTesting
Future<String?> loadOcrStopRequest(int bookId) async {
  final prefs = await SharedPreferences.getInstance();
  return _loadOcrStopRequest(prefs, bookId, reload: true);
}

Future<String?> _loadOcrStopRequest(
  SharedPreferences prefs,
  int bookId, {
  bool reload = false,
}) async {
  if (reload) {
    await prefs.reload();
  }
  return prefs.getString('$ocrStopRequestKeyPrefix$bookId');
}

Future<void> _saveIdleOcrProgress(SharedPreferences prefs, int bookId) {
  return OcrProgress.save(
    prefs,
    bookId,
    const OcrProgress(completed: 0, total: 0, status: OcrStatus.idle),
  );
}

Future<void> _finalizeActiveOcrJobAsCancelled({
  required SharedPreferences prefs,
  required int bookId,
}) async {
  await _clearActiveOcrJob(bookId);
}

@visibleForTesting
Future<OcrProgress> buildScheduledOcrProgress({
  required String cacheFilePath,
  int? reservedPages,
}) async {
  var completed = 0;
  var total = reservedPages ?? 0;
  final cacheFile = File(cacheFilePath);
  if (await cacheFile.exists()) {
    try {
      final cacheJson =
          json.decode(await cacheFile.readAsString()) as Map<String, dynamic>;
      final mokuroBook = MokuroBook.fromJson(cacheJson);
      final pendingPageCount = mokuroBook.pages
          .where((page) => _pageNeedsOcr(mokuroBook, page))
          .length;
      if (pendingPageCount > 0) {
        completed = mokuroBook.pages.length - pendingPageCount;
        total = mokuroBook.pages.length;
      } else if (pagesNeedWordSegmentation(mokuroBook.pages)) {
        final pagesNeedingSegmentation = mokuroBook.pages
            .where(pageNeedsWordSegmentation)
            .length;
        completed = mokuroBook.pages.length - pagesNeedingSegmentation;
        total = mokuroBook.pages.length;
      } else if (mokuroBook.pages.isNotEmpty) {
        completed = mokuroBook.pages.length;
        total = mokuroBook.pages.length;
      }
    } catch (_) {
      // Leave total at the reserved/fallback value if the cache is unreadable.
    }
  }

  return OcrProgress(
    completed: completed,
    total: total,
    status: OcrStatus.running,
  );
}

Future<void> _saveScheduledOcrProgress({
  required int bookId,
  required String cacheFilePath,
  int? reservedPages,
}) async {
  final prefs = await SharedPreferences.getInstance();
  final progress = await buildScheduledOcrProgress(
    cacheFilePath: cacheFilePath,
    reservedPages: reservedPages,
  );
  await OcrProgress.save(prefs, bookId, progress);
}

@visibleForTesting
Future<OcrTaskExecutionMode> determineOcrTaskExecutionMode({
  required String cacheFilePath,
}) async {
  // An iOS background task gets seconds, not the minutes a volume needs, and
  // cannot reach the app's own channels; scans there run while the app is open.
  if (defaultTargetPlatform == TargetPlatform.iOS) {
    return OcrTaskExecutionMode.foreground;
  }
  final cacheFile = File(cacheFilePath);
  if (!await cacheFile.exists()) {
    return OcrTaskExecutionMode.workmanager;
  }

  try {
    final cacheJson =
        json.decode(await cacheFile.readAsString()) as Map<String, dynamic>;
    final safTreeUri = cacheJson['safTreeUri'] as String?;
    final safImageDirRelativePath =
        cacheJson['safImageDirRelativePath'] as String?;
    final linkedPdfFilePath = cacheJson['linkedPdfFilePath'] as String?;
    if (linkedPdfFilePath?.isNotEmpty ?? false) {
      return OcrTaskExecutionMode.foreground;
    }
    if ((safTreeUri?.isNotEmpty ?? false) &&
        (safImageDirRelativePath?.isNotEmpty ?? false)) {
      return OcrTaskExecutionMode.foreground;
    }
  } catch (_) {
    // Fall back to WorkManager if the cache cannot be parsed yet.
  }

  return OcrTaskExecutionMode.workmanager;
}

Future<Uint8List?> _readOcrPageImageBytes({
  required MokuroBook mokuroBook,
  required MokuroPage page,
  required String imageDir,
  PdfPages? linkedPdf,
}) async {
  final linkedPdfPath = mokuroBook.linkedPdfFilePath;
  if (linkedPdfPath != null) {
    final pdf = linkedPdf;
    if (pdf == null) return null;
    return pdf.renderBytes(page.pageIndex, widthPx: 1600);
  }

  if (mokuroBook.safTreeUri != null &&
      mokuroBook.safImageDirRelativePath != null) {
    final relativePath = p.posix.join(
      mokuroBook.safImageDirRelativePath!,
      page.imageFileName,
    );
    return AndroidSafService.readBytesFromTreePath(
      mokuroBook.safTreeUri!,
      relativePath,
    );
  }

  final imageFile = File(p.join(imageDir, page.imageFileName));
  if (!imageFile.existsSync()) {
    return null;
  }
  return imageFile.readAsBytes();
}

String _describeMissingPageImage({
  required MokuroBook mokuroBook,
  required MokuroPage page,
  required String imageDir,
}) {
  if (mokuroBook.safTreeUri != null &&
      mokuroBook.safImageDirRelativePath != null) {
    return OcrFailure.pageImageAccessLost.code(
      p.posix.join(mokuroBook.safImageDirRelativePath!, page.imageFileName),
    );
  }
  return OcrFailure.pageImageMissing.code(p.join(imageDir, page.imageFileName));
}

/// iOS scans run inside the app, so one that was `running` when the app last
/// died is not running any more. Marks it cancelled: the badge stops claiming
/// progress, and pressing Start again continues, because finished pages are
/// skipped. A no-op elsewhere (WorkManager re-runs its own tasks).
Future<void> resetInterruptedIosOcr() async {
  if (defaultTargetPlatform != TargetPlatform.iOS) return;
  final prefs = await SharedPreferences.getInstance();
  for (final bookId in _runningOcrBookIds(prefs)) {
    final progress = OcrProgress.load(prefs, bookId)!;
    await OcrProgress.save(
      prefs,
      bookId,
      OcrProgress(
        completed: progress.completed,
        total: progress.total,
        status: OcrStatus.cancelled,
        avgSecondsPerPage: progress.avgSecondsPerPage,
      ),
    );
    await _clearActiveOcrJob(bookId);
  }
}

/// What one page adds to the time the ETA is averaged over. iOS suspends the
/// app, and the page loop with it, in the background while the clock runs on;
/// a page that spans a suspension would otherwise inflate the ETA for the rest
/// of the scan.
// ponytail: a cap (three average pages, never under 10 s), not a lifecycle
// observer; this file has no widget binding. Observe the lifecycle if a slow
// server ever makes honest pages hit the cap.
@visibleForTesting
int activePageMillis({
  required int pageMs,
  required int activeMsBefore,
  required int pagesBefore,
  required bool suspends,
}) {
  if (!suspends || pagesBefore <= 0) return pageMs;
  return math.min(pageMs, math.max(10000, 3 * activeMsBefore ~/ pagesBefore));
}

/// iOS applies a full restore inside the running app, so this process's page
/// loops must stop writing into the library first. Best effort: a loop sees
/// its stop request at the next page boundary.
Future<void> pauseRunningIosOcr() async {
  if (defaultTargetPlatform != TargetPlatform.iOS) return;
  final prefs = await SharedPreferences.getInstance();
  for (final bookId in _runningOcrBookIds(prefs)) {
    await cancelOcrTask(bookId);
  }
}

List<int> _runningOcrBookIds(SharedPreferences prefs) => [
  for (final key in prefs.getKeys())
    if (key.startsWith(ocrProgressKeyPrefix))
      if (int.tryParse(key.substring(ocrProgressKeyPrefix.length))
          case final bookId?)
        if (OcrProgress.load(prefs, bookId)?.status == OcrStatus.running)
          bookId,
];

/// Schedule an OCR task for a book. [ndlModelDir] is the NDL text-line
/// model that reads long lines in on-device Vision scans (iOS).
Future<void> scheduleOcrTask({
  required int bookId,
  required String cacheFilePath,
  required String imageDir,
  String? jobId,
  int? reservedPages,
  List<int>? selectedPages,
  bool replace = false,
  bool onDevice = false,
  String? ndlModelDir,
}) async {
  if ((jobId == null) != (reservedPages == null)) {
    throw ArgumentError('jobId and reservedPages must be provided together.');
  }

  await _clearOcrStopRequest(bookId);
  final leaseId = await _claimRemoteLease(
    bookId: bookId,
    cachePath: cacheFilePath,
    selectedPages: selectedPages,
    replace: replace,
  );

  try {
    final executionMode = await determineOcrTaskExecutionMode(
      cacheFilePath: cacheFilePath,
    );
    if (executionMode == OcrTaskExecutionMode.foreground) {
      debugPrint('[OCR_WORKER] Using foreground OCR bookId=$bookId');
      await _saveScheduledOcrProgress(
        bookId: bookId,
        cacheFilePath: cacheFilePath,
        reservedPages: reservedPages,
      );
      if (jobId != null) {
        await _storeActiveOcrJob(bookId, jobId);
      } else {
        await _clearActiveOcrJob(bookId);
      }

      // On iOS a continued-processing task keeps the scan going after the
      // user leaves Mekuru; if iOS or the user ends it, the scan pauses and
      // can be resumed from the sheet like any paused scan.
      final workId = 'ocr:$bookId';
      BackgroundWork.instance.start(
        workId,
        BackgroundJobKind.scan,
        onStopped: () => unawaited(cancelOcrTask(bookId)),
      );
      unawaited(() async {
        try {
          await _processOcrTask({
            'bookId': bookId,
            'cacheFilePath': cacheFilePath,
            'imageDir': imageDir,
            'leaseId': ?leaseId,
            'selectedPages': ?selectedPages,
            'replace': replace,
            'onDevice': onDevice,
            'ndlModelDir': ?ndlModelDir,
            ...?jobId == null ? null : {'jobId': jobId},
            ...?reservedPages == null ? null : {'reservedPages': reservedPages},
          });
        } catch (error, stackTrace) {
          debugPrint('[OCR_WORKER] Foreground OCR failed: $error');
          FlutterError.reportError(
            FlutterErrorDetails(
              exception: error,
              stack: stackTrace,
              library: 'ocr_background_worker',
              context: ErrorDescription('while running in-process OCR'),
            ),
          );
          // Don't leave the badge on "running" (the WorkManager path saves
          // this in its dispatcher).
          try {
            final prefs = await SharedPreferences.getInstance();
            final last = OcrProgress.load(prefs, bookId);
            await OcrProgress.save(
              prefs,
              bookId,
              OcrProgress(
                completed: last?.completed ?? 0,
                total: last?.total ?? 0,
                status: OcrStatus.failed,
                errorMessage: ocrErrorCode(error),
              ),
            );
          } catch (_) {
            // Best effort; launch resets a scan left running.
          }
        } finally {
          BackgroundWork.instance.finish(workId);
        }
      }());
      return;
    }

    await Workmanager().registerOneOffTask(
      '$ocrTaskTagPrefix$bookId',
      ocrTaskName,
      inputData: {
        'bookId': bookId,
        'cacheFilePath': cacheFilePath,
        'imageDir': imageDir,
        'leaseId': ?leaseId,
        'selectedPages': ?(LocalMangaOcr.available ? null : selectedPages),
        'replace': replace,
        ...?jobId == null ? null : {'jobId': jobId},
        ...?reservedPages == null ? null : {'reservedPages': reservedPages},
      },
      tag: '$ocrTaskTagPrefix$bookId',
      constraints: Constraints(networkType: NetworkType.connected),
      backoffPolicy: BackoffPolicy.exponential,
      existingWorkPolicy: ExistingWorkPolicy.replace,
    );
    await _saveScheduledOcrProgress(
      bookId: bookId,
      cacheFilePath: cacheFilePath,
      reservedPages: reservedPages,
    );

    if (jobId != null) {
      await _storeActiveOcrJob(bookId, jobId);
    } else {
      await _clearActiveOcrJob(bookId);
    }
  } catch (_) {
    await _cancelWorkmanagerTask(bookId);
    if (LocalMangaOcr.available && leaseId != null) {
      await LocalMangaOcr.channel.invokeMethod('releaseRemote', {
        'id': leaseId,
      });
    }
    rethrow;
  }
}

/// Cancel an OCR task for a book.
Future<void> cancelOcrTask(int bookId) async {
  if (LocalMangaOcr.available) {
    await LocalMangaOcr.channel.invokeMethod('cancelBook', {
      'bookId': bookId,
      'backend': 'remote',
    });
  }
  final prefs = await SharedPreferences.getInstance();
  final existingProgress = OcrProgress.load(prefs, bookId);
  await _setOcrStopRequest(bookId, OcrStopRequest.paused);
  await OcrProgress.save(
    prefs,
    bookId,
    OcrProgress(
      completed: existingProgress?.completed ?? 0,
      total: existingProgress?.total ?? 0,
      status: OcrStatus.cancelled,
    ),
  );
  await _finalizeActiveOcrJobAsCancelled(prefs: prefs, bookId: bookId);
  await _cancelWorkmanagerTask(bookId);
}

/// iOS never hands a scan to WorkManager (see
/// [determineOcrTaskExecutionMode]), and `workmanager_apple` throws on
/// `cancelByTag`.
Future<void> _cancelWorkmanagerTask(int bookId) async {
  if (defaultTargetPlatform == TargetPlatform.iOS) return;
  await Workmanager().cancelByTag('$ocrTaskTagPrefix$bookId');
}

/// Remove queued/running OCR work and hide persisted OCR progress state.
Future<void> clearOcrTaskState(int bookId) async {
  if (LocalMangaOcr.available) {
    await LocalMangaOcr.channel.invokeMethod('cancelBook', {'bookId': bookId});
  }
  final prefs = await SharedPreferences.getInstance();
  await _setOcrStopRequest(bookId, OcrStopRequest.deleted);
  await _saveIdleOcrProgress(prefs, bookId);
  await _finalizeActiveOcrJobAsCancelled(prefs: prefs, bookId: bookId);
  await _cancelWorkmanagerTask(bookId);
}
