import 'package:mekuru/features/manga/presentation/widgets/local_ocr_widgets.dart';
import 'package:mekuru/features/manga/presentation/widgets/local_ocr_page_overlay.dart';
import 'package:mekuru/features/manga/presentation/providers/local_ocr_providers.dart';
import 'package:mekuru/features/manga/presentation/widgets/ocr_action_sheet.dart';
import 'dart:async';
import 'dart:io';
import 'dart:math' show max;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:local_manga_ocr/local_manga_ocr.dart';
import 'package:mekuru/core/database/database_provider.dart';
import 'package:mekuru/features/manga/data/services/ocr_page_selection.dart';
import 'package:mekuru/core/platform/image_convert.dart';
import 'package:mekuru/features/library/presentation/providers/library_providers.dart';
import 'package:mekuru/features/manga/data/models/mokuro_models.dart';
import 'package:mekuru/features/manga/data/services/ocr_background_worker.dart';
import 'package:mekuru/features/manga/presentation/providers/manga_reader_providers.dart';
import 'package:mekuru/features/manga/data/services/page_spread_calculator.dart';
import 'package:mekuru/features/manga/data/services/manga_page_splitter.dart';
import 'package:mekuru/features/manga/presentation/widgets/manga_page_view.dart';
import 'package:mekuru/features/manga/presentation/widgets/manga_seek_page_preview.dart';
import 'package:mekuru/features/manga/presentation/widgets/manga_reader_settings_sheet.dart';
import 'package:mekuru/features/manga/presentation/widgets/manga_bubble_magnifier.dart';
import 'package:mekuru/features/manga/presentation/widgets/manga_scroll_view.dart';
import 'package:mekuru/features/manga/presentation/widgets/manga_spread_view.dart';
import 'package:mekuru/features/reader/data/models/reader_settings.dart';
import 'package:mekuru/features/reader/data/reader_session_tracker.dart';
import 'package:mekuru/features/reader/data/services/mecab_service.dart';
import 'package:mekuru/features/manga/presentation/providers/ocr_progress_provider.dart';
import 'package:mekuru/features/reader/presentation/reader_interaction_logic.dart';
import 'package:mekuru/features/reader/presentation/reader_orientation_lock.dart';
import 'package:mekuru/features/reader/presentation/widgets/reader_page_navigation.dart';
import 'package:mekuru/features/reader/presentation/widgets/bluetooth_page_turn_listener.dart';
import 'package:mekuru/features/reader/presentation/providers/reader_providers.dart';
import 'package:mekuru/features/reader/presentation/widgets/lookup_sheet.dart';
import 'package:mekuru/features/reader/presentation/widgets/bookmarks_sheet.dart';
import 'package:mekuru/features/reader/presentation/widgets/reader_settings/reader_settings_sheet_scaffold.dart';
import 'package:mekuru/features/settings/presentation/providers/app_settings_providers.dart';
import 'package:mekuru/features/settings/presentation/screens/reading_settings_screen.dart';
import 'package:mekuru/features/stats/data/repositories/stats_repository.dart';
import 'package:mekuru/features/stats/presentation/providers/stats_providers.dart';
import 'package:mekuru/l10n/l10n.dart';
import 'package:mekuru/features/sync/presentation/providers/sync_providers.dart';
import 'package:mekuru/shared/utils/haptics.dart';
import 'package:mekuru/shared/utils/reader_system_bars.dart';
import 'package:mekuru/shared/widgets/android_saf_image.dart';
import 'package:mekuru/shared/widgets/reader_seek_bar.dart';
import 'package:mekuru/shared/utils/app_routes.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

/// Manga reader screen — renders manga pages with word overlays.
///
/// Takes a [Book] with `bookType == 'manga'`. Loads the cached page data
/// from `pages_cache.json` and displays images in a [PageView] with
/// interactive word tap targets for dictionary lookup.
///
/// Supports RTL (default) and LTR reading directions. Center tap toggles
/// controls; edge taps navigate pages. Pinch-to-zoom is handled by each
/// [MangaPageView] via [InteractiveViewer].
class MangaReaderScreen extends ConsumerStatefulWidget {
  final Book book;
  final String? initialCfi;

  const MangaReaderScreen({super.key, required this.book, this.initialCfi});

  @override
  ConsumerState<MangaReaderScreen> createState() => _MangaReaderScreenState();
}

class _MangaReaderScreenState extends ConsumerState<MangaReaderScreen>
    with WidgetsBindingObserver {
  late final ReaderBrightnessNotifier _brightnessNotifier;
  late final ReaderSessionTracker _sessionTracker;
  late final StatsRepository _statsRepository;

  late PageController _pageController;
  int _currentPage = 0;
  int _currentSourcePage = 0;
  int? _currentSplitPart;
  bool? _lastDoublePageSplit;

  /// Where the scroll view was left last time: its exact offset, used while
  /// the reader is still on that page.
  ({int page, double offset})? _scrollResume;
  bool _showControls = false;
  bool _isZoomed = false;
  bool _isComputingAutoCrop = false;
  bool _autoCropComputedThisSession = false;

  /// Set once this book, opened with Auto-Crop on but without crop bounds,
  /// has been offered the computation, so the offer is not repeated after a
  /// cancel or a failure.
  bool _autoCropOfferedOnOpen = false;

  /// Non-null while precaching is paused for a slider seek; see
  /// [_holdPrecacheDuringSeek].
  Timer? _seekPrecacheHoldTimer;
  Timer? _adjacentPrecacheTimer;
  Timer? _autoPageTurnTimer;
  bool _adjacentPrecacheInFlight = false;
  bool _adjacentPrecacheRequested = false;

  bool get _seekPrecacheHold => _seekPrecacheHoldTimer != null;

  // View mode keys for cross-widget navigation
  final _scrollViewKey = GlobalKey<MangaScrollViewState>();
  final _spreadViewKey = GlobalKey<MangaSpreadViewState>();

  // Word highlight state — shown while a lookup sheet is active
  _WordHighlight? _highlight;
  int _lookupRequestId = 0;

  /// This book's own page direction (picked in the settings sheet, or
  /// declared by its file: see [mangaBookDirection]); null follows the
  /// global setting.
  late final _bookDirection = ValueNotifier<ReaderDirection?>(
    mangaBookDirection(
      widget.book.overrideReadingDirection,
      widget.book.pageProgressionDirection,
    ),
  );

  /// This book's "Shift pairs by one page" (Spread view).
  late final _spreadShift = ValueNotifier(
    widget.book.mangaSpreadShift ?? false,
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _sessionTracker = ReaderSessionTracker(bookFormat: 'manga');
    _statsRepository = ref.read(statsRepositoryProvider);
    // Restore the last read page. The scroll view saves 'scroll:<offset>',
    // with the page it was on as the book's progress.
    final cfi = widget.initialCfi ?? widget.book.lastReadCfi ?? '';
    if (cfi.startsWith('manga:')) {
      _currentSourcePage = max(
        0,
        int.tryParse(cfi.substring('manga:'.length)) ?? 0,
      );
      _currentPage = _currentSourcePage;
    } else if (cfi.startsWith('split:')) {
      final parts = cfi.split(':');
      _currentSourcePage = parts.length > 1 ? int.tryParse(parts[1]) ?? 0 : 0;
      _currentSplitPart = parts.length > 2 ? int.tryParse(parts[2]) : null;
      _currentPage = _currentSourcePage;
      if (parts.length > 4 && parts[3] == 'scroll') {
        final offset = double.tryParse(parts[4]);
        if (offset != null) {
          _scrollResume = (page: _currentSourcePage, offset: offset);
        }
      }
    } else if (cfi.startsWith('scroll:')) {
      _currentPage = max(
        0,
        (widget.book.readProgress * (widget.book.totalPages - 1)).round(),
      );
      final offset = double.tryParse(cfi.substring('scroll:'.length));
      if (offset != null) _scrollResume = (page: _currentPage, offset: offset);
      _currentSourcePage = _currentPage;
    } else {
      _currentPage = int.tryParse(cfi) ?? 0;
      _currentSourcePage = _currentPage;
    }
    _pageController = PageController(initialPage: _currentPage);
    _brightnessNotifier = ref.read(readerBrightnessProvider.notifier);
    _bookDirection.addListener(_onBookDirectionPicked);
    _spreadShift.addListener(_onSpreadShiftPicked);

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      // Idempotent — app startup usually hydrated these already.
      await ref.read(readerSettingsProvider.notifier).loadPersistedSettings();
      if (!mounted) return;
      _configureAutoPageTurn();
      unawaited(
        ReaderOrientationLock.apply(
          ref.read(readerSettingsProvider).orientation,
        ),
      );
      if (ref.read(readerSettingsProvider).keepScreenOn) {
        WakelockPlus.enable();
      }
      unawaited(_brightnessNotifier.applyForReaderOpen());
      unawaited(_syncRemoteProgress());
    });

    unawaited(setReaderSystemBarsVisible(false));

    // Dismiss the library's "OCR Complete" overlay after the user opens
    // this manga once.
    unawaited(_acknowledgeCompletedOcrOverlay());
  }

  @override
  void dispose() {
    _emitSessionSummary('closed');
    WidgetsBinding.instance.removeObserver(this);
    _seekPrecacheHoldTimer?.cancel();
    _adjacentPrecacheTimer?.cancel();
    _autoPageTurnTimer?.cancel();
    unawaited(ReaderOrientationLock.reset());
    _pageController.dispose();
    _bookDirection.dispose();
    _spreadShift.dispose();
    unawaited(_brightnessNotifier.resetBrightness());
    WakelockPlus.disable();
    unawaited(setReaderSystemBarsVisible(true));
    // Release cached manga page bitmaps so memory is reclaimed immediately
    // when returning to the library.
    PaintingBinding.instance.imageCache.clear();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _autoPageTurnTimer?.cancel();
      _autoPageTurnTimer = null;
      _emitSessionSummary('backgrounded');
    } else if (state == AppLifecycleState.resumed) {
      _sessionTracker.resume();
      _configureAutoPageTurn();
    }
  }

  void _emitSessionSummary(String endReason) {
    final summary = _sessionTracker.takeSummary(endReason: endReason);
    if (summary == null) return;
    unawaited(
      _statsRepository.recordSessionSummary(
        summary: summary,
        bookId: widget.book.id,
      ),
    );
  }

  void _recordLookupResolved(bool hit) {
    _sessionTracker.recordLookup(hit: hit);
  }

  void _configureAutoPageTurn() {
    _autoPageTurnTimer?.cancel();
    _autoPageTurnTimer = null;
    if (!mounted) return;
    final settings = ref.read(readerSettingsProvider);
    if (!settings.mangaAutoPageTurn) return;
    _autoPageTurnTimer = Timer.periodic(
      Duration(seconds: settings.autoPageTurnIntervalSeconds),
      (_) => _advanceMangaAutomatically(),
    );
  }

  void _advanceMangaAutomatically() {
    if (!mounted || _isZoomed || !(ModalRoute.isCurrentOf(context) ?? true)) {
      return;
    }
    final asyncBook = ref.read(mangaPagesProvider(widget.book.id));
    final sourceBook = switch (asyncBook) {
      AsyncData<MokuroBook>(:final value) => value,
      _ => null,
    };
    if (sourceBook == null) return;

    final settings = ref.read(readerSettingsProvider);
    final direction = _bookDirection.value ?? settings.mangaReadingDirection;
    final isRtl = direction == ReaderDirection.rtl;
    final displayBook = settings.mangaSplitDoublePages
        ? splitWideMangaPages(sourceBook, isRtl: isRtl)
        : sourceBook;
    final totalPages = displayBook.pages.length;
    if (totalPages <= 1 || _currentPage >= totalPages - 1) return;

    final spreads = settings.mangaViewMode == MangaViewMode.twoPageSpread
        ? computeSpreads(
            displayBook.pages,
            isRtl: isRtl,
            bookRtl: switch (widget.book.pageProgressionDirection) {
              'rtl' => true,
              'ltr' => false,
              _ => null,
            },
            detectWidePages: settings.mangaDetectSpreads,
            shift: _spreadShift.value,
          )
        : const <PageSpread>[];
    _navigate(1, totalPages, spreads);
  }

  void _recordPageCharacters(
    Iterable<int> pageIndexes, [
    List<MokuroPage>? displayPages,
  ]) {
    final manga = ref.read(mangaPagesProvider(widget.book.id)).value;
    if (manga == null) return;
    final pages = displayPages ?? manga.pages;
    final indexes = pageIndexes
        .where((index) => index >= 0 && index < pages.length)
        .toList(growable: false);
    if (indexes.isEmpty) return;
    final characters = indexes.fold<int>(0, (total, index) {
      final page = pages[index];
      return total +
          page.blocks.fold<int>(
            0,
            (pageTotal, block) =>
                pageTotal +
                block.lines.fold<int>(
                  0,
                  (lineTotal, line) => lineTotal + line.runes.length,
                ),
          );
    });
    final sourceIndexes = indexes
        .map((index) => pages[index].sourcePageIndex ?? index)
        .toSet();
    _sessionTracker.recordCharactersRead(
      characters,
      pageKey: 'manga:${sourceIndexes.join(',')}',
    );
  }

  /// Pauses adjacent-page precaching while a slider seek is in flight: every
  /// page the seek animation sweeps past reports a page change, and
  /// precaching each would fire image reads for pages never shown. The timer
  /// is re-armed on every slider tick, so the hold outlives the last one by
  /// enough to cover its page-turn animation, then precaches around wherever
  /// the seek landed.
  void _holdPrecacheDuringSeek() {
    _seekPrecacheHoldTimer?.cancel();
    _seekPrecacheHoldTimer = Timer(const Duration(seconds: 1), () {
      _seekPrecacheHoldTimer = null;
      if (mounted) _precacheAdjacentPages();
    });
  }

  /// The page indexes currently on screen.
  ///
  /// Two-page spread view shows both pages of the current spread. Single-page
  /// and scroll view show one: in scroll view that is the page at the viewport
  /// centre, so a page counts as displayed once it becomes the current page,
  /// even though neighbouring pages may be partly visible too.
  List<int> _visiblePageIndexes(
    MangaViewMode viewMode,
    List<PageSpread> spreads,
  ) {
    if (viewMode == MangaViewMode.twoPageSpread && spreads.isNotEmpty) {
      return _spreadPageIndexes(
        spreads[spreadIndexForPage(spreads, _currentPage)],
      );
    }
    return [_currentPage];
  }

  List<int> _spreadPageIndexes(PageSpread spread) => [
    if (spread.leftPageIndex != null) spread.leftPageIndex!,
    if (spread.rightPageIndex != null) spread.rightPageIndex!,
  ];

  List<int> _sourcePageIndexes(
    Iterable<int> displayIndexes,
    List<MokuroPage> displayPages,
  ) => {
    for (final index in displayIndexes)
      if (index >= 0 && index < displayPages.length)
        displayPages[index].sourcePageIndex ?? displayPages[index].pageIndex,
  }.toList(growable: false);

  /// Handles a settled page change. [displayedPages] lists every page index
  /// that just became visible — two in spread view; [page] alone by default.
  void _onPageChanged(int page, int totalPages, {List<int>? displayedPages}) {
    if (page != _currentPage) _sessionTracker.recordPageTurn();
    setState(() => _currentPage = page);
    final currentDisplayPage = page >= 0 && page < _activeDisplayPages.length
        ? _activeDisplayPages[page]
        : null;
    _currentSourcePage = currentDisplayPage?.sourcePageIndex ?? page;
    _currentSplitPart = currentDisplayPage?.splitPart;
    _recordPageCharacters(displayedPages ?? [page], _activeDisplayPages);

    // Save progress: the position is the lower page on screen, the progress
    // the furthest one, so ending on the last two pages finishes the book.
    ref
        .read(bookRepositoryProvider)
        .updateProgress(
          widget.book.id,
          currentDisplayPage?.sourceImageCrop != null
              ? 'split:$_currentSourcePage:${_currentSplitPart ?? 0}'
              : _currentSourcePage.toString(),
          progress: readProgressFor(displayedPages ?? [page], totalPages),
        );

    _precacheAdjacentPages();
  }

  List<MokuroPage> _activeDisplayPages = const [];

  /// Defers background image decoding until the page-turn animation settles.
  /// The old path decoded up to four full page images at once on every page
  /// change, competing with the visible frame for CPU, memory, and raster
  /// upload bandwidth.
  void _precacheAdjacentPages() {
    if (_seekPrecacheHold) return;

    _adjacentPrecacheTimer?.cancel();
    _adjacentPrecacheTimer = Timer(const Duration(milliseconds: 360), () {
      _adjacentPrecacheTimer = null;
      unawaited(_precacheAdjacentPagesNow());
    });
  }

  Future<void> _precacheAdjacentPagesNow() async {
    if (_seekPrecacheHold || !mounted) return;
    if (_adjacentPrecacheInFlight) {
      _adjacentPrecacheRequested = true;
      return;
    }

    // Spread pages decode at half-screen width, so full-width precache
    // entries would never be hit; the PageView's implicit scrolling already
    // preloads the adjacent spreads at the width they render at.
    final viewMode = ref.read(readerSettingsProvider).mangaViewMode;
    if (viewMode != MangaViewMode.singlePage ||
        ref.read(readerSettingsProvider).mangaSplitDoublePages) {
      return;
    }

    final asyncBook = ref.read(mangaPagesProvider(widget.book.id));
    final mokuroBook = switch (asyncBook) {
      AsyncData<MokuroBook>(:final value) => value,
      _ => null,
    };
    if (mokuroBook == null || !mounted) return;
    if (mokuroBook.linkedArchiveFilePath != null ||
        mokuroBook.linkedPdfFilePath != null ||
        mokuroBook.safArchiveRelativePath != null) {
      return;
    }

    // Keep a single next page warm. PageView keeps its directly adjacent page
    // alive in normal mode; this extra decode is useful for e-reader jumps,
    // but several parallel full-page decodes caused visible frame drops.
    final offsets = ref.read(lowRamModeProvider) ? const [1] : const [1, -1];
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final cacheWidth = (screenWidth * dpr).toInt();

    final pageAtStart = _currentPage;
    _adjacentPrecacheInFlight = true;
    try {
      for (final offset in offsets) {
        if (!mounted || _seekPrecacheHold || _currentPage != pageAtStart) {
          break;
        }
        final idx = pageAtStart + offset;
        if (idx < 0 || idx >= mokuroBook.pages.length) continue;

        final page = mokuroBook.pages[idx];
        final safImagePath = mokuroBook.safImagePathFor(page);
        // Same keys as the page views build, so a precached page is a hit.
        final provider = safImagePath != null
            ? ResizeImage(
                AndroidSafImageProvider(
                  treeUri: mokuroBook.safTreeUri,
                  relativePath: safImagePath,
                ),
                width: cacheWidth,
              )
            : fileImage(
                File('${mokuroBook.imageDirPath}/${page.imageFileName}'),
                cacheWidth: cacheWidth,
              );

        await precacheImage(
          provider,
          context,
          onError: (_, _) {}, // missing/unreadable page images fail on display
        );
      }
    } finally {
      _adjacentPrecacheInFlight = false;
      if (_adjacentPrecacheRequested) {
        _adjacentPrecacheRequested = false;
        _precacheAdjacentPages();
      }
    }
  }

  Future<void> _acknowledgeCompletedOcrOverlay() async {
    final prefs = await SharedPreferences.getInstance();
    final progress = OcrProgress.load(prefs, widget.book.id);
    if (progress?.status == OcrStatus.completed) {
      await OcrProgress.clear(prefs, widget.book.id);
      if (mounted) {
        ref.invalidate(ocrProgressProvider(widget.book.id));
      }
    }
  }

  void _toggleControls() {
    _setControlsVisible(!_showControls);
  }

  void _setControlsVisible(bool visible) {
    if (_showControls == visible) return;
    setState(() => _showControls = visible);
    unawaited(setReaderSystemBarsVisible(visible));
  }

  /// Whether programmatic page turns animate: off for e-reader displays, and
  /// while the system asks for reduced motion (page-turn scroll animations
  /// don't shorten themselves the way other animations do).
  bool get _animatePageTurns {
    final settings = ref.read(readerSettingsProvider);
    final explicitAnimation =
        settings.pageTurnAnimation != PageTurnAnimation.current;
    return (settings.readerAnimations || explicitAnimation) &&
        !MediaQuery.disableAnimationsOf(context);
  }

  // E-reader mode swipe tracking. Raw pointer events instead of a gesture
  // recognizer: the page views' physics are disabled in this mode, and a
  // Listener can never steal pinch-zoom or word taps from the arena.
  Offset? _ereaderSwipeDownPosition;
  int _ereaderActivePointers = 0;
  bool _ereaderMultiTouch = false;

  void _onEreaderPointerDown(PointerDownEvent event) {
    _ereaderActivePointers += 1;
    if (_ereaderActivePointers > 1) {
      _ereaderMultiTouch = true;
      _ereaderSwipeDownPosition = null;
    } else {
      _ereaderMultiTouch = false;
      _ereaderSwipeDownPosition = event.position;
    }
  }

  void _onEreaderPointerCancel(PointerCancelEvent event) {
    if (_ereaderActivePointers > 0) _ereaderActivePointers -= 1;
    _ereaderSwipeDownPosition = null;
  }

  void _onEreaderPointerUp(
    PointerUpEvent event,
    MangaViewMode viewMode,
    ReaderDirection direction,
    int totalPages,
    List<PageSpread> spreads,
  ) {
    if (_ereaderActivePointers > 0) _ereaderActivePointers -= 1;
    final downPosition = _ereaderSwipeDownPosition;
    _ereaderSwipeDownPosition = null;
    if (downPosition == null ||
        _ereaderMultiTouch ||
        _ereaderActivePointers > 0 ||
        _isZoomed ||
        // Scroll mode keeps its native (direct-manipulation) scrolling.
        viewMode == MangaViewMode.scroll) {
      return;
    }

    final screenSize = MediaQuery.sizeOf(context);
    final intent = resolveEreaderSwipeIntent(
      downX: downPosition.dx,
      upX: event.position.dx,
      downY: downPosition.dy,
      upY: event.position.dy,
      screenWidth: screenSize.width,
      screenHeight: screenSize.height,
      readingDirection: direction,
    );
    switch (intent) {
      case ReaderNavigationIntent.goForward:
        _navigate(1, totalPages, spreads);
      case ReaderNavigationIntent.goBackward:
        _navigate(-1, totalPages, spreads);
      case ReaderNavigationIntent.toggleControls:
      case ReaderNavigationIntent.none:
        break;
    }
  }

  /// Pull server progress for a linked book; when the server is ahead,
  /// move there (the DB row was already updated by the sync service).
  Future<void> _syncRemoteProgress() async {
    final remote = await ref
        .read(progressSyncServiceProvider)
        .syncOnOpen(widget.book);
    var page = remote?.page;
    if (!mounted || page == null) return;
    // Kavita reports a completed chapter as pageNum == pages, one past the
    // last index; clamp like every other navigation path does.
    final total = widget.book.totalPages;
    if (total > 0) page = page.clamp(0, total - 1);
    if (page == _currentPage) return;
    if (_pageController.hasClients) {
      _pageController.jumpToPage(page);
    } else {
      // The PageView hasn't built yet (pages still loading) — swap in a
      // controller that starts at the remote page.
      final previous = _pageController;
      setState(() {
        _currentPage = page!;
        _pageController = PageController(initialPage: page);
      });
      previous.dispose();
    }
  }

  void _goToPage(int page, int totalPages) {
    final clamped = page.clamp(0, totalPages - 1);
    if (!_animatePageTurns) {
      _pageController.jumpToPage(clamped);
      return;
    }
    _pageController.animateToPage(
      clamped,
      duration: switch (ref.read(readerSettingsProvider).pageTurnAnimation) {
        PageTurnAnimation.current => const Duration(milliseconds: 150),
        PageTurnAnimation.fade => const Duration(milliseconds: 260),
        PageTurnAnimation.slide => const Duration(milliseconds: 320),
      },
      curve: switch (ref.read(readerSettingsProvider).pageTurnAnimation) {
        PageTurnAnimation.current => Curves.easeInOut,
        PageTurnAnimation.fade ||
        PageTurnAnimation.slide => Curves.easeOutCubic,
      },
    );
  }

  /// Navigate forward or backward by [delta] pages/spreads depending on mode.
  void _navigate(int delta, int totalPages, List<PageSpread> spreads) {
    final viewMode = ref.read(readerSettingsProvider).mangaViewMode;
    switch (viewMode) {
      case MangaViewMode.singlePage:
        _goToPage(_currentPage + delta, totalPages);
      case MangaViewMode.twoPageSpread:
        if (spreads.isNotEmpty) {
          final si = spreadIndexForPage(spreads, _currentPage);
          _spreadViewKey.currentState?.goToSpread(
            si + delta,
            animate: _animatePageTurns,
          );
        }
      case MangaViewMode.scroll:
        _scrollViewKey.currentState?.scrollByScreens(
          delta,
          animate: _animatePageTurns,
        );
    }
  }

  void _clearHighlight() {
    if (_highlight != null) {
      setState(() => _highlight = null);
    }
  }

  void _onWordTapped(
    int pageIndex,
    MokuroWord word,
    MokuroTextBlock block,
    Offset globalPosition,
  ) {
    // Determine top vs bottom positioning — if the word is in the bottom
    // half of the screen, show the sheet at the top to avoid covering it.
    final screenHeight = MediaQuery.of(context).size.height;
    final showAtTop = globalPosition.dy > screenHeight * 0.5;

    // Read transparency preference
    final transparent = ref.read(readerSettingsProvider).mangaTransparentLookup;

    // Instant feedback: highlight the tapped word's box. Refined to the
    // resolved word's span once the lookup completes.
    setState(() {
      _highlight = _WordHighlight(
        pageIndex: pageIndex,
        rects: [word.boundingBox],
      );
    });

    // Hide controls if visible
    if (_showControls) {
      _setControlsVisible(false);
    }

    final requestId = ++_lookupRequestId;
    unawaited(
      _openLookupSheet(
        pageIndex: pageIndex,
        word: word,
        block: block,
        showAtTop: showAtTop,
        transparent: transparent,
        requestId: requestId,
      ),
    );
  }

  Future<void> _openLookupSheet({
    required int pageIndex,
    required MokuroWord word,
    required MokuroTextBlock block,
    required bool showAtTop,
    required bool transparent,
    required int requestId,
  }) async {
    final resolved = await ref
        .read(mangaWordLookupResolverProvider)
        .resolve(word, block);
    if (!mounted || requestId != _lookupRequestId) return;
    final lookup = resolved.result;

    // Grow the highlight to cover the word that was actually looked up —
    // compound resolution can extend past (or start before) the tapped token.
    final highlight = _WordHighlight(
      pageIndex: pageIndex,
      rects: resolved.highlightRects,
    );
    final current = _highlight;
    if (current == null ||
        current.pageIndex != highlight.pageIndex ||
        !listEquals(current.rects, highlight.rects)) {
      setState(() => _highlight = highlight);
    }

    final restoredLookupTerm = await ref
        .read(mangaLookupOverrideStorageProvider)
        .loadOverride(
          bookId: widget.book.id,
          surfaceForm: lookup.surfaceForm,
          dictionaryForm: lookup.dictionaryForm,
        );
    if (!mounted || requestId != _lookupRequestId) return;

    final sheet = showAtTop
        ? _showTopSheet(highlight, lookup, transparent, restoredLookupTerm)
        : _showBottomSheet(highlight, lookup, transparent, restoredLookupTerm);
    await sheet;
    if (!mounted || requestId != _lookupRequestId) return;
    _clearHighlight();
  }

  Future<void> _saveLookupOverride(
    WordLookupResult lookup,
    String editedLookupTerm,
  ) async {
    final storage = ref.read(mangaLookupOverrideStorageProvider);
    final trimmedLookupTerm = editedLookupTerm.trim();
    if (trimmedLookupTerm.isEmpty) {
      return;
    }

    if (trimmedLookupTerm == lookup.dictionaryForm) {
      await storage.removeOverride(
        bookId: widget.book.id,
        surfaceForm: lookup.surfaceForm,
        dictionaryForm: lookup.dictionaryForm,
      );
      return;
    }

    await storage.saveOverride(
      bookId: widget.book.id,
      surfaceForm: lookup.surfaceForm,
      dictionaryForm: lookup.dictionaryForm,
      lookupTerm: trimmedLookupTerm,
    );
  }

  Future<void> _showBottomSheet(
    _WordHighlight highlight,
    WordLookupResult lookup,
    bool transparent,
    String? restoredLookupTerm,
  ) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: transparent ? Colors.transparent : null,
      barrierColor: transparent ? Colors.black.withAlpha(30) : null,
      sheetAnimationStyle: _animatePageTurns
          ? null
          : AnimationStyle.noAnimation,
      builder: (_) => LookupSheet(
        selectedText: lookup.dictionaryForm,
        surfaceForm: lookup.surfaceForm,
        sentenceContext: lookup.sentenceContext,
        initialEditedText: restoredLookupTerm,
        editable: true,
        transparent: transparent,
        saveSource: 'manga',
        onLookupResolved: _recordLookupResolved,
        onWordSaved: _sessionTracker.recordWordSaved,
        onTermSubmitted: (value) {
          unawaited(_saveLookupOverride(lookup, value));
        },
        onEditingStarted: () {
          setState(() => _highlight = highlight);
        },
        onEditingEnded: () {
          // Keep highlight while sheet is still open
        },
      ),
    );
  }

  Future<void> _showTopSheet(
    _WordHighlight highlight,
    WordLookupResult lookup,
    bool transparent,
    String? restoredLookupTerm,
  ) {
    return showGeneralDialog(
      context: context,
      barrierDismissible: true,
      barrierLabel: context.l10n.readerDismiss,
      barrierColor: transparent ? Colors.black.withAlpha(30) : Colors.black54,
      transitionDuration: _animatePageTurns
          ? const Duration(milliseconds: 300)
          : Duration.zero,
      pageBuilder: (context, animation, secondaryAnimation) {
        return Align(
          alignment: Alignment.topCenter,
          child: Material(
            color: Colors.transparent,
            child: LookupSheet(
              selectedText: lookup.dictionaryForm,
              surfaceForm: lookup.surfaceForm,
              sentenceContext: lookup.sentenceContext,
              initialEditedText: restoredLookupTerm,
              showAtTop: true,
              editable: true,
              transparent: transparent,
              saveSource: 'manga',
              onLookupResolved: _recordLookupResolved,
              onWordSaved: _sessionTracker.recordWordSaved,
              onTermSubmitted: (value) {
                unawaited(_saveLookupOverride(lookup, value));
              },
              onEditingStarted: () {
                setState(() => _highlight = highlight);
              },
              onEditingEnded: () {
                // Keep highlight while sheet is still open
              },
            ),
          ),
        );
      },
      transitionBuilder: (context, animation, secondaryAnimation, child) {
        return SlideTransition(
          position: Tween<Offset>(begin: const Offset(0, -1), end: Offset.zero)
              .animate(
                CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
              ),
          child: child,
        );
      },
    );
  }

  void _onBookDirectionPicked() {
    setState(() {});
    unawaited(
      ref
          .read(bookRepositoryProvider)
          .updateReadingDirectionOverride(
            widget.book.id,
            _bookDirection.value?.storageValue,
          ),
    );
  }

  void _onSpreadShiftPicked() {
    setState(() {});
    unawaited(
      ref
          .read(bookRepositoryProvider)
          .updateMangaSpreadShift(widget.book.id, _spreadShift.value),
    );
  }

  void _handleTap(
    TapUpDetails details,
    int totalPages,
    ReaderDirection direction, [
    List<PageSpread> spreads = const [],
  ]) {
    if (_isZoomed) return; // Don't navigate when zoomed

    final screenSize = MediaQuery.sizeOf(context);
    final normalizedX = (details.globalPosition.dx / screenSize.width)
        .clamp(0.0, 1.0)
        .toDouble();
    final normalizedY = (details.globalPosition.dy / screenSize.height)
        .clamp(0.0, 1.0)
        .toDouble();

    final readerSettings = ref.read(readerSettingsProvider);
    final intent = resolveTapIntent(
      normalizedX: normalizedX,
      normalizedY: normalizedY,
      readingDirection: direction,
      centerZoneWidthFraction: mangaCenterTapZoneWidthFromEdgeZoneWidth(
        readerSettings.mangaPageTurnEdgeZoneWidthFraction,
      ),
      scrollView: readerSettings.mangaViewMode == MangaViewMode.scroll,
    );
    _runIntent(intent, totalPages, spreads);
  }

  void _runIntent(
    ReaderNavigationIntent intent,
    int totalPages,
    List<PageSpread> spreads,
  ) {
    switch (intent) {
      case ReaderNavigationIntent.toggleControls:
        _toggleControls();
      case ReaderNavigationIntent.goForward:
        _navigate(1, totalPages, spreads);
      case ReaderNavigationIntent.goBackward:
        _navigate(-1, totalPages, spreads);
      case ReaderNavigationIntent.none:
        break;
    }
  }

  Future<void> _togglePageBookmark({required int sourcePageCount}) async {
    final cfi = 'manga:$_currentSourcePage';
    final repository = ref.read(bookmarkRepositoryProvider);
    final existing = await repository.getBookmarkAtCfi(widget.book.id, cfi);
    if (existing != null) {
      await repository.deleteBookmark(existing.id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.readerBookmarkRemoved)),
      );
      return;
    }

    final denominator = sourcePageCount <= 1 ? 1 : sourcePageCount - 1;
    await repository.addBookmark(
      bookId: widget.book.id,
      cfi: cfi,
      progress: (_currentSourcePage / denominator).clamp(0.0, 1.0),
      chapterTitle: context.l10n.readerPageOf(
        page: _currentSourcePage + 1,
        total: sourcePageCount <= 0 ? 1 : sourcePageCount,
      ),
    );
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(context.l10n.readerPageBookmarked)));
  }

  void _showSettingsSheet(MokuroBook mokuroBook) {
    showReaderSettingsSheet(
      context: context,
      builder: (sheetContext) => MangaReaderSettingsSheet(
        hasComputedAutoCrop: mokuroBook.hasAutoCropBounds,
        onAutoCropToggled: (value) =>
            _handleAutoCropToggle(ref, mokuroBook, value),
        onAutoCropRerun: () => _handleAutoCropRerun(ref),
        onOpenAllSettings: () {
          AppHaptics.light();
          Navigator.of(sheetContext).pop();
          unawaited(_openAllSettingsFromReader());
        },
        bookDirection: _bookDirection,
        spreadShift: _spreadShift,
      ),
    );
  }

  /// The manga reader hides the system bars; restore them for the settings
  /// screen and re-apply the reader state when returning.
  Future<void> _openAllSettingsFromReader() async {
    await setReaderSystemBarsVisible(true);
    if (!mounted) return;
    await Navigator.of(context).push(
      namedRoute('reading_settings', (_) => const ReadingSettingsScreen()),
    );
    if (!mounted) return;
    await setReaderSystemBarsVisible(_showControls);
  }

  Future<void> _handleAutoCropToggle(
    WidgetRef ref,
    MokuroBook mokuroBook,
    bool enable,
  ) async {
    if (!enable) {
      ref.read(readerSettingsProvider.notifier).setMangaAutoCrop(false);
      return;
    }

    if (_isComputingAutoCrop) return;

    final latestAsyncBook = ref.read(mangaPagesProvider(widget.book.id));
    final latestLoadedBook = switch (latestAsyncBook) {
      AsyncData<MokuroBook>(:final value) => value,
      _ => null,
    };
    final bookForAutoCropCheck = latestLoadedBook ?? mokuroBook;
    final alreadyAutoCropped =
        _autoCropComputedThisSession ||
        bookForAutoCropCheck.autoCropVersion >=
            MokuroBook.currentAutoCropVersion;
    if (alreadyAutoCropped) {
      _autoCropComputedThisSession = true;
      ref.read(readerSettingsProvider.notifier).setMangaAutoCrop(true);
      return;
    }

    await _runAutoCropComputation(ref, force: false, enableAfterCompute: true);
  }

  Future<void> _handleAutoCropRerun(WidgetRef ref) {
    return _runAutoCropComputation(
      ref,
      force: true,
      enableAfterCompute: ref.read(readerSettingsProvider).mangaAutoCrop,
    );
  }

  Future<void> _runAutoCropComputation(
    WidgetRef ref, {
    required bool force,
    required bool enableAfterCompute,
  }) async {
    if (_isComputingAutoCrop) return;
    final l10n = context.l10n;
    final whiteThreshold = ref.read(autoCropWhiteThresholdProvider);

    final dialogTitle = force
        ? l10n.mangaAutoCropRerunDialogTitle
        : l10n.mangaAutoCropComputeTitle;
    final dialogBody = force
        ? l10n.mangaAutoCropRerunDialogBody
        : l10n.mangaAutoCropComputeBody;
    final progressBody = force
        ? l10n.mangaAutoCropRecomputingProgress
        : l10n.mangaAutoCropComputingProgress;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(dialogTitle),
        content: Text(dialogBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.commonContinue),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    _isComputingAutoCrop = true;
    BuildContext? progressDialogContext;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      useRootNavigator: true,
      builder: (dialogContext) {
        progressDialogContext = dialogContext;
        return AlertDialog(
          content: Row(
            children: [
              const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              ),
              const SizedBox(width: 12),
              Expanded(child: Text(progressBody)),
            ],
          ),
        );
      },
    );

    try {
      await ref
          .read(bookRepositoryProvider)
          .ensureMangaAutoCropComputed(
            widget.book,
            force: force,
            whiteThreshold: whiteThreshold,
          );
      _autoCropComputedThisSession = true;
      ref.invalidate(mangaPagesProvider(widget.book.id));
      ref
          .read(readerSettingsProvider.notifier)
          .setMangaAutoCrop(enableAfterCompute);
      if (force && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.mangaAutoCropBoundsRefreshed)),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.mangaAutoCropSetupFailed(details: '$e'))),
        );
      }
    } finally {
      _isComputingAutoCrop = false;
      if (progressDialogContext != null && progressDialogContext!.mounted) {
        Navigator.of(progressDialogContext!).pop();
      }
    }
  }

  bool _ocrSheetOpen = false;
  Future<void> _showOcrOptions(MokuroBook manga, List<int> pages) async {
    if (_ocrSheetOpen) return;
    _ocrSheetOpen = true;
    try {
      await showOcrActionSheet(
        context,
        widget.book,
        visiblePages: pages,
        initialManga: manga,
      );
    } finally {
      _ocrSheetOpen = false;
    }
  }

  /// The pages on screen as of the last build, for callbacks that outlive it.
  List<int> _visiblePages = const [];

  /// Opens the options sheet for whatever is on screen when it is tapped; the
  /// page may have turned since the snack bar appeared.
  SnackBarAction _ocrOptionsAction() => SnackBarAction(
    label: context.l10n.localOcrOptions,
    onPressed: () {
      final manga = ref.read(mangaPagesProvider(widget.book.id)).value;
      if (manga != null) _showOcrOptions(manga, _visiblePages);
    },
  );

  /// Tap on the OCR button: recognize the visible pages that lack OCR, or
  /// offer to replace when every visible page already has it.
  Future<void> _quickOcr(
    MokuroBook manga,
    List<int> pages, {
    bool replace = false,
  }) async {
    if (_ocrSheetOpen) return;
    // Until the user has started a scan from the sheet there is no engine to
    // tap through to: show them the choices instead of guessing one from
    // their OCR history.
    final remembered = await rememberedOcrBackend();
    if (!mounted || _ocrSheetOpen) return;
    if (remembered == null) return _showOcrOptions(manga, pages);
    final backend = ocrBackendFor(widget.book, remembered);
    final targets = quickOcrTargets(manga, pages, replace: replace);
    if (targets.isEmpty) {
      final l = context.l10n;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          // A snack bar with an action stays up until dismissed by default.
          persist: false,
          content: Text(l.localOcrAlreadyDone),
          action: SnackBarAction(
            label: l.localOcrReplace,
            onPressed: () => _quickOcr(manga, pages, replace: true),
          ),
        ),
      );
      return;
    }
    _ocrSheetOpen = true;
    try {
      await runLocalOcrAction(context, () async {
        final started = await startOcr(
          context,
          ref,
          widget.book,
          manga,
          backend: backend,
          pages: targets,
          policy: replace
              ? OcrExistingPolicy.replace
              : OcrExistingPolicy.missingOnly,
        );
        if (!started || !mounted) return;
        final l = context.l10n;
        final receipt = backend == OcrBackend.remote
            ? l.localOcrQuickStartedRemote
            : l.localOcrQuickStartedOnDevice;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            persist: false,
            content: Text(
              receipt(
                count: targets.length,
                pages: targets.map((index) => index + 1).join(', '),
              ),
            ),
            action: _ocrOptionsAction(),
          ),
        );
      });
    } finally {
      _ocrSheetOpen = false;
    }
  }

  /// Remote OCR runs in a background worker that only reports through
  /// [ocrProgressProvider]; without this the reader would learn nothing of it.
  void _onRemoteOcrProgress(
    AsyncValue<OcrProgress?>? previous,
    AsyncValue<OcrProgress?> next,
  ) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    switch (remoteOcrChange(previous, next)) {
      case RemoteOcrChange.none:
        return;
      case RemoteOcrChange.pagesCommitted:
        final finished = next.value?.status == OcrStatus.completed;
        // A reload re-parses the whole cache, so a whole-manga job only earns
        // one while it can still change what is on screen.
        final manga = ref.read(mangaPagesProvider(widget.book.id)).value;
        if (finished ||
            manga == null ||
            _visiblePages.any((page) => !manga.pages[page].hasOcr(manga))) {
          ref.invalidate(mangaPagesProvider(widget.book.id));
        }
        if (!finished) return;
        // The user is looking at the result, so the library cover need not
        // keep announcing it.
        unawaited(_acknowledgeCompletedOcrOverlay());
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(context.l10n.ocrComplete)));
      case RemoteOcrChange.failed:
        // Stays up until dismissed (the default with an action): nothing else
        // in the reader says the scan died.
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(switch (next.value?.errorMessage) {
                final message? => describeOcrFailure(context.l10n, message),
                null => context.l10n.ocrFailed,
              }),
              action: _ocrOptionsAction(),
            ),
          );
    }
  }

  @override
  Widget build(BuildContext context) {
    final pagesAsync = ref.watch(mangaPagesProvider(widget.book.id));
    final bookmarks =
        ref.watch(bookmarksForBookProvider(widget.book.id)).asData?.value ??
        const <Bookmark>[];
    final lowRamMode = ref.watch(lowRamModeProvider);
    // Select a record so unrelated settings churn (brightness, font size)
    // can't rebuild the whole reader behind an open settings sheet.
    final (
      viewMode,
      globalDirection,
      mangaAutoCropEnabled,
      _, // readerAnimations, read through _animatePageTurns
      volumeKeys,
      bluetoothPageTurn,
      detectSpreads,
      splitDoublePages,
      pageTurnAnimation,
      seekPreview,
      autoScroll,
    ) = ref.watch(
      readerSettingsProvider.select(
        (s) => (
          s.mangaViewMode,
          s.mangaReadingDirection,
          s.mangaAutoCrop,
          s.readerAnimations,
          s.volumeKeyPageTurn,
          s.bluetoothPageTurn,
          s.mangaDetectSpreads,
          s.mangaSplitDoublePages,
          s.pageTurnAnimation,
          s.seekPreview,
          s.mangaAutoScroll,
        ),
      ),
    );
    final animatePageTurns = _animatePageTurns;
    final autoCrop = mangaAutoCropEnabled;
    ref.listen(
      localOcrJobProvider(widget.book.id).select((job) => job?.succeeded),
      (previous, next) {
        if (previous != next && next != null && next > 0) {
          ref.invalidate(mangaPagesProvider(widget.book.id));
        }
      },
    );

    ref.listen(readerSettingsProvider, (previous, next) {
      if (previous?.orientation != next.orientation) {
        unawaited(ReaderOrientationLock.apply(next.orientation));
      }
      if (previous?.mangaAutoPageTurn != next.mangaAutoPageTurn ||
          previous?.autoPageTurnIntervalSeconds !=
              next.autoPageTurnIntervalSeconds) {
        _configureAutoPageTurn();
      }
    });

    ref.listen(ocrProgressProvider(widget.book.id), _onRemoteOcrProgress);

    ref.listen(localOcrJobProvider(widget.book.id), (previous, next) {
      if ((previous?.isActive ?? false) &&
          (next?.canResume ?? false) &&
          mounted) {
        final reason = localOcrReason(context, next!.reason);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              reason.isEmpty ? localOcrPhase(context, next) : reason,
            ),
          ),
        );
      }
    });

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: readerSystemBarsOverlayStyle,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: pagesAsync.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (error, _) => Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.error_outline, size: 48, color: Colors.red),
                  const SizedBox(height: 16),
                  Text(
                    context.l10n.mangaReaderFailedToLoad,
                    style: Theme.of(
                      context,
                    ).textTheme.titleMedium?.copyWith(color: Colors.white),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    error.toString(),
                    style: const TextStyle(color: Colors.white70),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          ),
          data: (mokuroBook) {
            final direction = _bookDirection.value ?? globalDirection;
            final isRtl = direction == ReaderDirection.rtl;
            final displayBook = splitDoublePages
                ? splitWideMangaPages(mokuroBook, isRtl: isRtl)
                : mokuroBook;
            if (_lastDoublePageSplit != splitDoublePages) {
              final lastDisplayIndex = displayBook.pages.length - 1;
              _currentPage = splitDoublePages
                  ? virtualPageForSource(
                      displayBook.pages,
                      _currentSourcePage,
                      splitPart: _currentSplitPart,
                    )
                  : lastDisplayIndex < 0
                  ? 0
                  : _currentSourcePage.clamp(0, lastDisplayIndex).toInt();
              _lastDoublePageSplit = splitDoublePages;
              final resume = _scrollResume;
              if (resume != null) {
                _scrollResume = (page: _currentPage, offset: resume.offset);
              }
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!mounted) return;
                if (displayBook.pages.isEmpty) return;
                switch (viewMode) {
                  case MangaViewMode.singlePage:
                    if (_pageController.hasClients) {
                      _pageController.jumpToPage(_currentPage);
                    }
                  case MangaViewMode.twoPageSpread:
                    _spreadViewKey.currentState?.goToSpread(
                      spreadIndexForPage(
                        computeSpreads(
                          displayBook.pages,
                          isRtl: isRtl,
                          detectWidePages: detectSpreads,
                          shift: _spreadShift.value,
                        ),
                        _currentPage,
                      ),
                      animate: false,
                    );
                  case MangaViewMode.scroll:
                    _scrollViewKey.currentState?.scrollToPage(
                      _currentPage,
                      animate: false,
                    );
                }
              });
            }
            _activeDisplayPages = displayBook.pages;
            final totalPages = displayBook.pages.length;
            if (totalPages == 0) {
              return Center(
                child: Text(
                  context.l10n.mangaReaderNoPages,
                  style: const TextStyle(color: Colors.white),
                ),
              );
            }

            // Clamp restored page to valid range
            if (_currentPage >= totalPages) {
              _currentPage = totalPages - 1;
            }

            // Precache adjacent pages on first data load and after rebuilds.
            // precacheImage is a no-op for already-cached images.
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _precacheAdjacentPages();
            });

            // The Auto-Crop switch is global, but crop bounds are computed per
            // book: a book opened with the switch on and no bounds yet is
            // offered the switch's own computation, once. Right after any
            // computation the reload still shows the pages without bounds.
            if (autoCrop &&
                !_autoCropOfferedOnOpen &&
                !_autoCropComputedThisSession &&
                !mokuroBook.hasAutoCropBounds) {
              _autoCropOfferedOnOpen = true;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!mounted) return;
                unawaited(
                  _runAutoCropComputation(
                    ref,
                    force: false,
                    enableAfterCompute: true,
                  ),
                );
              });
            }

            final spreads = viewMode == MangaViewMode.twoPageSpread
                ? computeSpreads(
                    displayBook.pages,
                    isRtl: isRtl,
                    bookRtl: switch (widget.book.pageProgressionDirection) {
                      'rtl' => true,
                      'ltr' => false,
                      _ => null,
                    },
                    detectWidePages: detectSpreads,
                    shift: _spreadShift.value,
                  )
                : <PageSpread>[];

            _visiblePages = _sourcePageIndexes(
              _visiblePageIndexes(viewMode, spreads),
              displayBook.pages,
            );
            void onIntent(ReaderNavigationIntent intent) =>
                _runIntent(intent, totalPages, spreads);

            void showBookmarks() {
              showModalBottomSheet<void>(
                context: context,
                isScrollControlled: true,
                builder: (_) => BookmarksSheet(
                  bookId: widget.book.id,
                  onNavigate: (cfi) {
                    if (!cfi.startsWith('manga:')) return;
                    final sourcePage = int.tryParse(
                      cfi.substring('manga:'.length),
                    );
                    if (sourcePage == null) return;
                    final page = virtualPageForSource(
                      displayBook.pages,
                      sourcePage,
                    );
                    if (page < 0 || page >= totalPages) return;
                    switch (viewMode) {
                      case MangaViewMode.singlePage:
                        _goToPage(page, totalPages);
                      case MangaViewMode.twoPageSpread:
                        _spreadViewKey.currentState?.goToSpread(
                          spreadIndexForPage(spreads, page),
                          animate: _animatePageTurns,
                        );
                      case MangaViewMode.scroll:
                        _scrollViewKey.currentState?.scrollToPage(
                          page,
                          animate: _animatePageTurns,
                        );
                    }
                  },
                ),
              );
            }

            final currentBookmarkCfi = 'manga:$_currentSourcePage';
            final currentPageBookmarked = bookmarks.any(
              (bookmark) => bookmark.cfi == currentBookmarkCfi,
            );

            return BluetoothPageTurnListener(
              enabled: bluetoothPageTurn,
              onIntent: onIntent,
              child: ReaderKeyNavigation(
                direction: direction,
                volumeKeys: volumeKeys,
                onIntent: onIntent,
                child: Stack(
                  children: [
                    // Page content with tap zones. In e-reader mode unzoomed
                    // swipes are detected from raw pointer events here (no
                    // gesture-arena entry that could fight pinch-zoom) and turn
                    // pages instantly; MangaZoomViewer handles every other swipe.
                    ReaderPageSemantics(
                      label: context.l10n.readerPageOf(
                        page: _currentPage + 1,
                        total: totalPages,
                      ),
                      onIntent: onIntent,
                      child: Listener(
                        onPointerDown: animatePageTurns
                            ? null
                            : _onEreaderPointerDown,
                        onPointerCancel: animatePageTurns
                            ? null
                            : _onEreaderPointerCancel,
                        onPointerUp: animatePageTurns
                            ? null
                            : (event) => _onEreaderPointerUp(
                                event,
                                viewMode,
                                direction,
                                totalPages,
                                spreads,
                              ),
                        child: GestureDetector(
                          // A screen reader's tap arrives at (0,0), which reads as
                          // an edge tap and turns the page; ReaderPageSemantics
                          // handles those instead.
                          excludeFromSemantics: true,
                          onTapUp: (details) => _handleTap(
                            details,
                            totalPages,
                            direction,
                            spreads,
                          ),
                          child: _buildViewContent(
                            displayBook,
                            viewMode,
                            spreads,
                            totalPages,
                            isRtl,
                            autoCrop,
                            animatePageTurns,
                            pageTurnAnimation,
                            autoScroll,
                          ),
                        ),
                      ),
                    ),

                    LocalOcrPageOverlay(
                      bookId: widget.book.id,
                      visiblePages: _visiblePages,
                    ),

                    // Top controls bar
                    if (_showControls)
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        child: ReaderBarScrim(
                          atTop: true,
                          child: SafeArea(
                            bottom: false,
                            child: Row(
                              children: [
                                IconButton(
                                  tooltip: context.l10n.commonBack,
                                  icon: const Icon(
                                    Icons.arrow_back,
                                    color: Colors.white,
                                  ),
                                  onPressed: () => Navigator.pop(context),
                                ),
                                Expanded(
                                  child: Text(
                                    widget.book.title,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 16,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                IconButton(
                                  tooltip: currentPageBookmarked
                                      ? context.l10n.readerRemoveBookmarkTooltip
                                      : context.l10n.readerBookmarkPageTooltip,
                                  icon: Icon(
                                    currentPageBookmarked
                                        ? Icons.bookmark
                                        : Icons.bookmark_border,
                                    color: currentPageBookmarked
                                        ? Colors.amber
                                        : Colors.white,
                                  ),
                                  onPressed: () => _togglePageBookmark(
                                    sourcePageCount: mokuroBook.pages.length,
                                  ),
                                ),
                                IconButton(
                                  tooltip:
                                      context.l10n.readerViewBookmarksTooltip,
                                  icon: const Icon(
                                    Icons.bookmarks_outlined,
                                    color: Colors.white,
                                  ),
                                  onPressed: showBookmarks,
                                ),
                                IconButton(
                                  tooltip:
                                      context.l10n.mangaBubbleMagnifierTitle,
                                  icon: const Icon(
                                    Icons.zoom_in_map,
                                    color: Colors.white,
                                  ),
                                  onPressed: () => showMangaBubbleMagnifier(
                                    context,
                                    mokuroBook,
                                    _visiblePages,
                                    imageContrast: ref
                                        .read(readerSettingsProvider)
                                        .imageContrast,
                                    imageGamma: ref
                                        .read(readerSettingsProvider)
                                        .imageGamma,
                                  ),
                                ),
                                if (!lowRamMode &&
                                    mokuroBook.safArchiveRelativePath == null &&
                                    mokuroBook.linkedArchiveFilePath == null)
                                  IconButton(
                                    tooltip:
                                        context.l10n.localOcrRecognizeQuick,
                                    icon: const Icon(
                                      Icons.document_scanner,
                                      color: Colors.white,
                                    ),
                                    onPressed: () =>
                                        _quickOcr(mokuroBook, _visiblePages),
                                    onLongPress: () => _showOcrOptions(
                                      mokuroBook,
                                      _visiblePages,
                                    ),
                                  ),
                                IconButton(
                                  tooltip: context.l10n.settingsTitle,
                                  icon: const Icon(
                                    Icons.settings,
                                    color: Colors.white,
                                  ),
                                  onPressed: () =>
                                      _showSettingsSheet(mokuroBook),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),

                    // Bottom controls bar with page slider
                    if (_showControls)
                      Positioned(
                        bottom: 0,
                        left: 0,
                        right: 0,
                        child: ReaderSeekBar(
                          value: _currentPage.toDouble(),
                          isRtl: isRtl,
                          max: (totalPages - 1).toDouble(),
                          divisions: totalPages > 1 ? totalPages - 1 : null,
                          leadingLabel: (value) => '${value.round() + 1}',
                          trailingLabel: '$totalPages',
                          showPreview: seekPreview,
                          previewBuilder: (value) => MangaSeekPagePreview(
                            book: displayBook,
                            pageIndex: value.round(),
                          ),
                          semanticValue: (value) => context.l10n.readerPageOf(
                            page: value.round() + 1,
                            total: totalPages,
                          ),
                          onChanged: (value) {
                            final page = value.round();
                            _holdPrecacheDuringSeek();
                            switch (viewMode) {
                              case MangaViewMode.singlePage:
                                _goToPage(page, totalPages);
                              case MangaViewMode.twoPageSpread:
                                final si = spreadIndexForPage(spreads, page);
                                _spreadViewKey.currentState?.goToSpread(
                                  si,
                                  animate: _animatePageTurns,
                                );
                              case MangaViewMode.scroll:
                                _scrollViewKey.currentState?.scrollToPage(
                                  page,
                                  animate: _animatePageTurns,
                                );
                            }
                          },
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  /// Builds the main content area, switching between single-page,
  /// two-page spread, and continuous scroll based on [viewMode].
  Widget _buildViewContent(
    MokuroBook mokuroBook,
    MangaViewMode viewMode,
    List<PageSpread> spreads,
    int totalPages,
    bool isRtl,
    bool autoCrop,
    bool animatePageTurns,
    PageTurnAnimation pageTurnAnimation,
    bool autoScroll,
  ) {
    final debugOverlay = ref.watch(mangaDebugWordOverlayProvider);
    final imageContrast = ref.watch(
      readerSettingsProvider.select((s) => s.imageContrast),
    );
    final imageGamma = ref.watch(
      readerSettingsProvider.select((s) => s.imageGamma),
    );
    _recordPageCharacters(
      _visiblePageIndexes(viewMode, spreads),
      mokuroBook.pages,
    );
    switch (viewMode) {
      case MangaViewMode.singlePage:
        // Sync page controller after a mode switch
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_pageController.hasClients &&
              (_pageController.page?.round() ?? 0) != _currentPage) {
            _pageController.jumpToPage(_currentPage);
          }
        });
        return PageView.builder(
          controller: _pageController,
          reverse: isRtl,
          // Keep the adjacent pages built and decoded so instant
          // (no-animation) jumps have pixels ready on the jump frame. Low
          // RAM mode builds only the page on screen; the next one is
          // precached.
          allowImplicitScrolling: !ref.watch(lowRamModeProvider),
          // Swipes come through each page's MangaZoomViewer (or, unzoomed
          // in e-reader mode, the raw-pointer Listener in build()), so the
          // PageView's own drag can't race pinch-zoom. The Clamping parent
          // stops those drags at the first and last page.
          physics: const NeverScrollableScrollPhysics(
            parent: ClampingScrollPhysics(),
          ),
          itemCount: totalPages,
          onPageChanged: (page) => _onPageChanged(page, totalPages),
          itemBuilder: (context, index) {
            final page = mokuroBook.pages[index];
            final pageView = MangaPageView(
              pageIndex: index,
              page: page,
              imageDirPath: mokuroBook.imageDirPath,
              linkedArchivePath: mokuroBook.linkedArchiveFilePath,
              linkedPdfPath: mokuroBook.linkedPdfFilePath,
              safTreeUri: mokuroBook.safTreeUri,
              safImageDirRelativePath: mokuroBook.safImageDirRelativePath,
              debugOverlay: debugOverlay,
              autoCrop: autoCrop,
              highlightedRects: _highlight?.rects ?? const [],
              highlightedPageIndex: _highlight?.pageIndex,
              onWordTapped: _onWordTapped,
              pageController: _pageController,
              animatePageTurns: animatePageTurns,
              onZoomChanged: (zoomed) {
                if (zoomed != _isZoomed) {
                  setState(() => _isZoomed = zoomed);
                }
              },
            );
            if (pageTurnAnimation != PageTurnAnimation.fade) return pageView;
            return AnimatedBuilder(
              animation: _pageController,
              child: pageView,
              builder: (context, child) {
                final pagePosition = _pageController.hasClients
                    ? (_pageController.page ?? index.toDouble())
                    : index.toDouble();
                final distance = (pagePosition - index).abs().clamp(0.0, 1.0);
                return Opacity(
                  opacity: (1 - distance).clamp(0.0, 1.0).toDouble(),
                  child: child,
                );
              },
            );
          },
        );

      case MangaViewMode.twoPageSpread:
        return MangaSpreadView(
          key: _spreadViewKey,
          mokuroBook: mokuroBook,
          spreads: spreads,
          initialSpreadIndex: spreadIndexForPage(spreads, _currentPage),
          isRtl: isRtl,
          animatePageTurns: animatePageTurns,
          pageTurnAnimation: pageTurnAnimation,
          debugOverlay: debugOverlay,
          autoCrop: autoCrop,
          imageContrast: imageContrast,
          imageGamma: imageGamma,
          highlightedRects: _highlight?.rects ?? const [],
          highlightedPageIndex: _highlight?.pageIndex,
          onWordTapped: _onWordTapped,
          onZoomChanged: (zoomed) {
            if (zoomed != _isZoomed) {
              setState(() => _isZoomed = zoomed);
            }
          },
          onSpreadChanged: (spreadIdx) {
            if (spreadIdx >= 0 && spreadIdx < spreads.length) {
              final spread = spreads[spreadIdx];
              _onPageChanged(
                spread.primaryPageIndex,
                totalPages,
                displayedPages: _spreadPageIndexes(spread),
              );
            }
          },
        );

      case MangaViewMode.scroll:
        return MangaScrollView(
          key: _scrollViewKey,
          mokuroBook: mokuroBook,
          bookId: widget.book.id,
          initialScrollOffset: _scrollResume?.page == _currentPage
              ? _scrollResume!.offset
              : mangaScrollPageTops(
                  mokuroBook.pages,
                  MediaQuery.sizeOf(context).width,
                )[_currentPage],
          debugOverlay: debugOverlay,
          autoCrop: autoCrop,
          autoScroll: autoScroll,
          highlightedRects: _highlight?.rects ?? const [],
          highlightedPageIndex: _highlight?.pageIndex,
          onWordTapped: _onWordTapped,
          onPageEstimateChanged: (page) {
            if (page != _currentPage) {
              _sessionTracker.recordPageTurn();
              setState(() => _currentPage = page);
              final visible = page >= 0 && page < mokuroBook.pages.length
                  ? mokuroBook.pages[page]
                  : null;
              if (visible != null) {
                _currentSourcePage = visible.sourcePageIndex ?? page;
                _currentSplitPart = visible.splitPart;
              }
              _recordPageCharacters([page], mokuroBook.pages);
            }
            // Progress is saved by MangaScrollView's debounced callback
          },
        );
    }
  }
}

/// The lookup highlight currently drawn on a page: image-space rects plus
/// the index of the page they belong to.
class _WordHighlight {
  final int pageIndex;
  final List<Rect> rects;

  const _WordHighlight({required this.pageIndex, required this.rects});
}
