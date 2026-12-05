import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, compute, defaultTargetPlatform, setEquals;
import 'package:flutter/gestures.dart'
    show GestureBinding, kDoubleTapSlop, kDoubleTapTimeout, kTouchSlop;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:local_manga_ocr/local_manga_ocr.dart';
import 'package:mekuru/core/database/database_provider.dart';
import 'package:mekuru/features/library/data/services/epub_parser.dart';
import 'package:mekuru/features/library/data/services/saf_book_reference.dart';
import 'package:mekuru/features/library/data/services/kindle_book_formats.dart';
import 'package:mekuru/features/manga/data/models/mokuro_models.dart';
import 'package:mekuru/features/manga/data/services/vision_page_ocr.dart';
import 'package:mekuru/features/manga/presentation/providers/local_ocr_providers.dart';
import 'package:mekuru/features/manga/presentation/widgets/manga_bubble_magnifier.dart';
import 'package:mekuru/features/reader/data/models/epub_models.dart';
import 'package:mekuru/features/reader/data/models/reader_settings.dart';
import 'package:mekuru/features/reader/data/reader_session_tracker.dart';
import 'package:mekuru/features/reader/data/services/book_search_session.dart';
import 'package:mekuru/features/reader/data/services/epub_file_resolver.dart';
import 'package:mekuru/features/reader/data/services/epub_image_zoom.dart';
import 'package:mekuru/features/reader/data/services/mecab_service.dart';
import 'package:mekuru/features/reader/data/services/reader_progress_persistence.dart';
import 'package:mekuru/features/reader/presentation/providers/reader_providers.dart';
import 'package:mekuru/features/reader/presentation/providers/user_font_providers.dart';
import 'package:mekuru/features/reader/presentation/reader_display_settings_mapper.dart';
import 'package:mekuru/features/reader/presentation/reader_interaction_logic.dart';
import 'package:mekuru/features/reader/presentation/reader_orientation_lock.dart';
import 'package:mekuru/features/reader/data/models/highlight_color.dart';
import 'package:mekuru/features/reader/presentation/widgets/book_search_sheet.dart';
import 'package:mekuru/features/reader/presentation/widgets/bookmarks_sheet.dart';
import 'package:mekuru/features/reader/presentation/widgets/bridge_transfer.dart';
import 'package:mekuru/features/reader/presentation/widgets/custom_epub_controller.dart';
import 'package:mekuru/features/reader/presentation/widgets/custom_epub_viewer.dart';
import 'package:mekuru/features/reader/presentation/widgets/epub_image_zoom_view.dart';
import 'package:mekuru/features/reader/presentation/widgets/epub_page_snapshot_zoom_view.dart';
import 'package:mekuru/features/reader/presentation/widgets/reader_settings/epub_reader_settings_sheet.dart';
import 'package:mekuru/features/reader/presentation/widgets/reader_settings/reader_settings_sheet_scaffold.dart';
import 'package:mekuru/features/reader/presentation/widgets/highlights_sheet.dart';
import 'package:mekuru/features/reader/presentation/widgets/lookup_sheet.dart';
import 'package:mekuru/features/reader/presentation/widgets/reader_page_navigation.dart';
import 'package:mekuru/features/reader/presentation/widgets/bluetooth_page_turn_listener.dart';
import 'package:mekuru/features/settings/presentation/providers/app_settings_providers.dart';
import 'package:mekuru/features/settings/presentation/screens/reading_settings_screen.dart';
import 'package:mekuru/features/settings/presentation/screens/downloads_screen.dart';
import 'package:mekuru/features/stats/data/repositories/stats_repository.dart';
import 'package:mekuru/features/stats/presentation/providers/stats_providers.dart';
import 'package:mekuru/l10n/l10n.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:mekuru/features/sync/data/models/remote_models.dart';
import 'package:mekuru/features/sync/presentation/providers/sync_providers.dart';
import 'package:mekuru/features/wanikani/presentation/providers/wanikani_providers.dart';
import 'package:mekuru/shared/utils/haptics.dart';
import 'package:mekuru/shared/utils/reader_system_bars.dart';
import 'package:mekuru/shared/widgets/reader_seek_bar.dart';
import 'package:mekuru/shared/utils/app_routes.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

Future<EpubMetadata> _parseEpubForLinkedZoom((String, String) args) =>
    EpubParser.parseEpub(args.$1, args.$2);

/// EPUB reader backed by a custom epub.js WebView bridge.
class ReaderScreen extends ConsumerStatefulWidget {
  final Book book;

  /// Where to open instead of the saved position: a bookmark or highlight
  /// picked in the library.
  final String? initialCfi;

  /// Optional chapter picker used by online novels that are opened as
  /// temporary EPUBs. The content still uses this screen's normal reader UI.
  final Future<void> Function(BuildContext context)? onShowNativeNovelEpisodes;

  /// Uses the rendered page position for short generated chapters, whose
  /// text-location tables can be too coarse for smooth progress reporting.
  final bool progressFromDisplayedPage;

  /// When reading a fetched web novel, the temporary EPUB is one episode of
  /// the whole work. These values map its page progress onto the book-wide
  /// progress bar and allow the bar to jump between episodes.
  final int? novelEpisodeIndex;
  final int? novelEpisodeCount;
  final double? initialDisplayedProgress;
  final Future<void> Function(BuildContext, int, double)? onNovelProgressSeek;

  const ReaderScreen({
    super.key,
    required this.book,
    this.initialCfi,
    this.onShowNativeNovelEpisodes,
    this.progressFromDisplayedPage = false,
    this.novelEpisodeIndex,
    this.novelEpisodeCount,
    this.initialDisplayedProgress,
    this.onNovelProgressSeek,
  });

  @override
  ConsumerState<ReaderScreen> createState() => _ReaderScreenState();
}

/// The CFI the reader opens at: [requested] when it is one, else the saved
/// position [saved] (which can also be empty or a legacy non-CFI value).
@visibleForTesting
String? readerStartCfi(String? requested, String? saved) {
  String? cfi(String? value) {
    final trimmed = value?.trim() ?? '';
    return trimmed.startsWith('epubcfi(') ? trimmed : null;
  }

  return cfi(requested) ?? cfi(saved);
}

class _ReaderScreenState extends ConsumerState<ReaderScreen>
    with WidgetsBindingObserver {
  static const _ttsChannel = MethodChannel('mekuru/reader_tts');
  final _epubController = CustomEpubController();
  final _epubFileResolver = EpubFileResolver();

  /// In-book search, kept while the reader is open so the results list
  /// reopens as it was left.
  late final _search = BookSearchSession(_epubController.searchBook);

  /// The reader's key-handling focus (see [ReaderKeyNavigation]).
  final _keyFocus = FocusNode(debugLabel: 'reader keys');

  late final ReaderBrightnessNotifier _brightnessNotifier;
  late final ReaderSettingsNotifier _readerSettingsNotifier;
  late final ReaderProgressPersistence _progressPersistence;
  late final ReaderSessionTracker _sessionTracker;
  late final StatsRepository _statsRepository;
  String? _epubPath;
  String? _linkedEpubTemporaryPath;
  String? _linkedZoomDirectory;
  Future<String>? _linkedZoomDirectoryFuture;

  // The added font sent to the viewer and the CSS family it was registered
  // under; null for the built-in fonts or when the file is missing.
  UserFontSend? _userFont;
  // The settings' font choice (`_fontChoice`) the viewer was last given.
  String? _userFontChoice;
  // The chosen added font was missing at open; say so once the page shows.
  bool _fontFallbackPending = false;
  int _userFontGeneration = 0;
  int _fontChangeToken = 0;
  // The bridge has one font buffer, so font changes run one at a time.
  Future<void> _fontChange = Future.value();
  bool _userFontFailureShown = false;

  List<_FlattenedChapter> _chapters = const [];
  bool _isLoading = true;
  // Opens immersive (controls and system bars hidden), same as the manga
  // reader; a center tap or swipe down brings the controls up.
  bool _showControls = false;
  bool _isEpubLoaded = false;
  bool _ttsSpeaking = false;
  bool _ttsStarting = false;
  final ValueNotifier<bool> _ttsActiveNotifier = ValueNotifier(false);
  int _ttsGeneration = 0;
  String? _ttsLastUtteranceId;
  bool _isRebuildingForDirection = false;

  // Viewer rebuilds tear down and recreate the WebView, which never completes
  // its load handshake while the reader is covered by an opaque route (e.g.
  // the Reading settings screen). Suppress rebuilds while covered and run one
  // deferred rebuild after returning.
  bool _suppressViewerRebuilds = false;
  bool _viewerRebuildDeferred = false;

  // The WebView's renderer died; a new viewer is built once the reader is
  // on top again (see _rebuildIfRendererGone).
  bool _rendererGone = false;

  bool _hasActiveSelection = false;
  bool _locationsReady = false;

  /// Newer server progress waiting for epub.js locations to exist before
  /// the reader can jump to it.
  RemoteProgress? _pendingRemoteProgress;
  EpubSelectionData? _selectionData;
  double _progress = 0.0;

  // Live page preview while scrubbing the slider: at most one bridge
  // navigation is in flight at a time; the latest drag target is held in
  // [_pendingSeek] and sent when the current one settles. A fast drag thumbs
  // through as many pages as epub.js can render instead of queueing a
  // display call per slider tick (which froze the slider entirely).
  bool _seekInFlight = false;
  bool _displayedSeekInFlight = false;
  bool _novelChapterSeekInFlight = false;
  bool _initialDisplayedProgressApplied = false;
  double? _pendingSeek;
  Timer? _seekSettleFallback;
  Timer? _seekPreviewCaptureTimer;
  Timer? _autoPageTurnTimer;
  Timer? _autoPageTurnWatchdog;
  bool _autoPageTurnInFlight = false;
  int _seekPreviewGeneration = 0;
  final ValueNotifier<({double progress, Uint8List bytes})?> _seekPreviewImage =
      ValueNotifier(null);
  static const _kSeekSettleTimeout = Duration(milliseconds: 400);
  String _currentCfi = '';
  bool _isCurrentPageBookmarked = false;
  int _bookmarkCheckGeneration = 0;
  bool _hasRestoredHighlights = false;
  String? _initialCfi;
  String? _errorMessage;
  int _viewerEpoch = 0;

  // Safety net for the JS-bridge load handshake — if `onLoaded` doesn't fire
  // within this window we surface the existing error+retry UI rather than
  // leave the user staring at a spinner forever.
  static const _kReaderLoadTimeout = Duration(seconds: 15);
  Timer? _loadWatchdog;

  // A tap on [_tappedImage] that would show or hide the controls, held back
  // for a second tap: a double tap opens the image instead. The second tap
  // is found among Flutter's pointer events ([_onPointer]).
  Timer? _imageTap;
  EpubImageRef? _tappedImage;
  ({Offset position, Duration time})? _lastPointerUp;
  Offset? _secondTapDown;
  // From a long press or double tap until the zoom viewer closes.
  bool _openingImage = false;

  // Book language (from DB or re-parsed for legacy books).
  String? _bookLanguage;

  /// The pending touch-down (normalized), for swipe vs. tap detection.
  /// [ScrollEdges] is where the scroll-view strip stood then; the bridge only
  /// sends it in scroll view, so non-null also means "a drag scrolls
  /// natively".
  ({double x, double y, ScrollEdges? edges})? _touchDown;

  @override
  void initState() {
    super.initState();
    _ttsChannel.setMethodCallHandler(_handleTtsEvent);
    WidgetsBinding.instance.addObserver(this);
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);

    _sessionTracker = ReaderSessionTracker(bookFormat: 'epub');

    unawaited(setReaderSystemBarsVisible(false));

    _brightnessNotifier = ref.read(readerBrightnessProvider.notifier);
    // Captured for dispose(), where `ref` is already unusable.
    _readerSettingsNotifier = ref.read(readerSettingsProvider.notifier);
    _statsRepository = ref.read(statsRepositoryProvider);
    // Capture the repository once so the persistence callback never reaches
    // back through `ref` after the widget begins unmounting (queued saves can
    // flush during dispose, when ConsumerStatefulElement disallows reads).
    final bookRepository = ref.read(readerBookRepositoryProvider);
    _progressPersistence = ReaderProgressPersistence(
      saveProgress: (cfi, progress, {href, hrefProgression}) {
        return bookRepository.updateProgress(
          widget.book.id,
          cfi,
          progress: progress,
          href: href,
          hrefProgression: hrefProgression,
        );
      },
    );

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      // An open at a picked position must stay there, so the server's
      // progress is not pulled; the first page saved pushes the new one.
      if (widget.initialCfi == null) unawaited(_syncRemoteProgress());
      await ref.read(readerSettingsProvider.notifier).loadPersistedSettings();
      if (!mounted) return;

      // Apply book-specific defaults (or per-book overrides if the user
      // previously changed the display settings for this book).
      _bookLanguage = widget.book.language;
      ref
          .read(readerSettingsProvider.notifier)
          .applyBookDefaults(
            bookId: widget.book.id,
            language: widget.book.language,
            pageProgressionDirection: widget.book.pageProgressionDirection,
            primaryWritingMode: widget.book.primaryWritingMode,
            hasVerticalCss: widget.book.hasVerticalCss,
            overrideVerticalText: widget.book.overrideVerticalText,
            overrideReadingDirection: widget.book.overrideReadingDirection,
            overrideFuriganaMode: widget.book.furiganaMode,
          );

      final settings = ref.read(readerSettingsProvider);
      _configureAutoPageTurn();
      unawaited(ReaderOrientationLock.apply(settings.orientation));
      if (settings.keepScreenOn) {
        WakelockPlus.enable();
      }
      // Fire-and-forget: brightness must not gate the EPUB load path.
      unawaited(_brightnessNotifier.applyForReaderOpen());

      if (!mounted) return;
      await _loadEpubData();
    });
  }

  /// Pull server progress for a linked book; a strictly-newer remote state
  /// was already persisted by the sync service — this just moves the view.
  Future<void> _syncRemoteProgress() async {
    final remote = await ref
        .read(progressSyncServiceProvider)
        .syncOnOpen(widget.book);
    if (!mounted || remote == null) return;
    _pendingRemoteProgress = remote;
    _maybeApplyRemoteProgress();
  }

  /// Progress percentages mean nothing before epub.js generates locations,
  /// so the jump waits for [_locationsReady].
  void _maybeApplyRemoteProgress() {
    final total = _pendingRemoteProgress?.totalProgression;
    if (total == null || !_locationsReady) return;
    _pendingRemoteProgress = null;
    if (widget.progressFromDisplayedPage) {
      _epubController.toDisplayedProgress(total.clamp(0.0, 1.0));
    } else {
      _epubController.toProgressPercentage(total.clamp(0.0, 1.0));
    }
  }

  @override
  void dispose() {
    _ttsGeneration++;
    unawaited(_ttsChannel.invokeMethod<void>('stop').catchError((_) {}));
    _ttsChannel.setMethodCallHandler(null);
    _emitSessionSummary('closed');
    WidgetsBinding.instance.removeObserver(this);
    _loadWatchdog?.cancel();
    _seekSettleFallback?.cancel();
    _seekPreviewCaptureTimer?.cancel();
    _autoPageTurnTimer?.cancel();
    _autoPageTurnWatchdog?.cancel();
    _seekPreviewGeneration++;
    _imageTap?.cancel();
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    _epubController.detach();
    _ttsActiveNotifier.dispose();
    _seekPreviewImage.dispose();
    unawaited(_deleteLinkedEpubTemporary());
    unawaited(_progressPersistence.dispose());
    unawaited(_brightnessNotifier.resetBrightness());
    _readerSettingsNotifier.clearCurrentBook();
    unawaited(setReaderSystemBarsVisible(true));
    unawaited(ReaderOrientationLock.reset());
    WakelockPlus.disable();
    _keyFocus.dispose();
    _search.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(_progressPersistence.flush());
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _autoPageTurnTimer?.cancel();
      _autoPageTurnTimer = null;
      _autoPageTurnWatchdog?.cancel();
      _autoPageTurnWatchdog = null;
      _autoPageTurnInFlight = false;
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

  /// Shows/hides the overlay controls; the Android system bars follow.
  void _setControlsVisible(bool visible) {
    if (_showControls == visible) return;
    setState(() => _showControls = visible);
    unawaited(setReaderSystemBarsVisible(visible));
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(readerSettingsProvider);
    final wanikaniKnownKanji = ref.watch(wanikaniKnownKanjiProvider);

    // The known set folds in both the threshold and background syncs, so
    // this is the one WaniKani trigger: re-pushing the mode makes the JS
    // side drop its annotation cache and re-annotate against the new set.
    ref.listen<Set<int>>(wanikaniKnownKanjiProvider, (previous, next) {
      // A sync that changed nothing must not re-annotate the open page.
      if (previous == null || setEquals(previous, next)) return;
      if (settings.furiganaMode == FuriganaMode.wanikani && _isEpubLoaded) {
        _epubController.setFuriganaMode(FuriganaMode.wanikani.storageValue);
      }
    });

    ref.listen<ReaderSettings>(readerSettingsProvider, (previous, next) {
      if (previous == null) {
        return;
      }

      if (previous.readingDirection != next.readingDirection ||
          previous.verticalText != next.verticalText ||
          previous.splitVerticalText != next.splitVerticalText ||
          previous.scrollView != next.scrollView) {
        debugPrint(
          '[READER] direction/verticalText changed: '
          'dir=${next.readingDirection} '
          'vertical=${next.verticalText} '
          'split=${next.splitVerticalText} '
          'scroll=${next.scrollView} '
          '(was dir=${previous.readingDirection} '
          'vertical=${previous.verticalText} '
          'split=${previous.splitVerticalText} '
          'scroll=${previous.scrollView})',
        );
        if (_suppressViewerRebuilds) {
          _viewerRebuildDeferred = true;
        } else {
          unawaited(_rebuildViewerForDirectionChange());
        }
      }

      if (previous.fontSize != next.fontSize && _isEpubLoaded) {
        _epubController.setFontSize(next.fontSize);
      }

      final marginsChanged =
          previous.horizontalPadding != next.horizontalPadding ||
          previous.verticalPadding != next.verticalPadding;
      if (marginsChanged && _isEpubLoaded) {
        _epubController.setMargins(
          next.horizontalPadding,
          next.verticalPadding,
        );
      }

      if (previous.lineSpacing != next.lineSpacing && _isEpubLoaded) {
        _epubController.setLineSpacing(next.lineSpacing);
      }

      final pageFormatChanged =
          previous.pageFormatEnabled != next.pageFormatEnabled ||
          previous.pageFormatCharactersPerLine !=
              next.pageFormatCharactersPerLine ||
          previous.pageFormatLinesPerPage != next.pageFormatLinesPerPage ||
          previous.pageFormatIndentCharacters !=
              next.pageFormatIndentCharacters;
      if (pageFormatChanged && _isEpubLoaded) {
        _epubController.setPageFormat(
          enabled: next.pageFormatEnabled,
          charactersPerLine: next.pageFormatCharactersPerLine,
          linesPerPage: next.pageFormatLinesPerPage,
          indentCharacters: next.pageFormatIndentCharacters,
        );
      }

      if ((previous.imageContrast != next.imageContrast ||
              previous.imageGamma != next.imageGamma) &&
          _isEpubLoaded) {
        _epubController.setImageAdjustments(
          next.imageContrast,
          next.imageGamma,
        );
      }

      if (previous.disableLinks != next.disableLinks && _isEpubLoaded) {
        _epubController.setDisableLinks(next.disableLinks);
      }

      if (previous.expandEpubImages != next.expandEpubImages && _isEpubLoaded) {
        _epubController.setExpandEpubImages(next.expandEpubImages);
      }

      if (previous.epubTwoPageSpread != next.epubTwoPageSpread &&
          _isEpubLoaded) {
        _epubController.setTwoPageSpread(
          next.epubTwoPageSpread && !next.scrollView,
        );
      }

      if (previous.autoScroll != next.autoScroll && _isEpubLoaded) {
        _epubController.setAutoScroll(next.autoScroll);
      }

      if (previous.pageTurnAnimation != next.pageTurnAnimation &&
          _isEpubLoaded) {
        _epubController.setPageTurnAnimation(next.pageTurnAnimation.name);
      }

      if (previous.epubAutoPageTurn != next.epubAutoPageTurn ||
          previous.autoPageTurnIntervalSeconds !=
              next.autoPageTurnIntervalSeconds) {
        _configureAutoPageTurn();
      }

      if (previous.orientation != next.orientation) {
        unawaited(ReaderOrientationLock.apply(next.orientation));
      }

      // A JLPT-level change while in aboveLevel re-pushes the mode: the JS
      // side clears its annotation cache and re-processes on that call.
      final furiganaChanged =
          previous.furiganaMode != next.furiganaMode ||
          (next.furiganaMode == FuriganaMode.aboveLevel &&
              previous.furiganaJlptLevel != next.furiganaJlptLevel);
      if (furiganaChanged && _isEpubLoaded) {
        _epubController.setFuriganaMode(next.furiganaMode.storageValue);
      }

      final colorChanged =
          previous.colorMode != next.colorMode ||
          (next.colorMode == ColorMode.sepia &&
              previous.sepiaIntensity != next.sepiaIntensity);
      if (colorChanged && _isEpubLoaded) _pushTheme(next);
      // The choice in effect: removing an added font while a built-in one
      // is in use changes the settings but not what the page shows.
      final fontChanged =
          previous.fontFamily != next.fontFamily ||
          _fontChoice(previous) != _fontChoice(next);
      // While the viewer loads or rebuilds, onLoaded picks the change up.
      if (fontChanged && _isEpubLoaded && !_isRebuildingForDirection) {
        _queueFontChange();
      }
    });

    final readerTheme = _readerTheme(settings);
    // iOS never letterboxes the Dynamic Island / notch, and the reader draws
    // edge to edge, so keep the page itself clear of it. Android is unchanged.
    final viewerInsets = defaultTargetPlatform == TargetPlatform.iOS
        ? MediaQuery.viewPaddingOf(context)
        : EdgeInsets.zero;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      // iPhone Duo's status bar sits beside the control bar, over the page.
      value:
          GlassVerticalBar.maybeOf(context) != null &&
              readerTheme.backgroundColor.computeLuminance() > 0.5
          ? readerSystemBarsOverlayStyle.copyWith(
              statusBarIconBrightness: Brightness.dark,
              statusBarBrightness: Brightness.light,
            )
          : readerSystemBarsOverlayStyle,
      child: Scaffold(
        backgroundColor: readerTheme.backgroundColor,
        body: _errorMessage != null
            ? _buildErrorState(context)
            : BluetoothPageTurnListener(
                enabled: settings.bluetoothPageTurn,
                onIntent: _executeNavigationIntent,
                child: ReaderKeyNavigation(
                  focusNode: _keyFocus,
                  direction: settings.readingDirection,
                  volumeKeys: settings.volumeKeyPageTurn,
                  onIntent: _executeNavigationIntent,
                  child: Stack(
                    children: [
                      if (_epubPath != null)
                        Positioned(
                          top: viewerInsets.top,
                          left: viewerInsets.left,
                          right: viewerInsets.right,
                          bottom: 0,
                          child: ReaderPageSemantics(
                            label: context.l10n.readingProgressPercent(
                              percent: (_progress * 100).round(),
                            ),
                            onIntent: _executeNavigationIntent,
                            child: CustomEpubViewer(
                              key: ValueKey(
                                'reader-${widget.book.id}-$_viewerEpoch',
                              ),
                              controller: _epubController,
                              epubPath: _epubPath!,
                              initialCfi: _initialCfi,
                              // epub.js uses direction to determine its pagination axis:
                              // 'rtl' → vertical axis (for vertical Japanese text),
                              // 'ltr' → horizontal axis.
                              // When vertical text is disabled, we MUST pass 'ltr' so
                              // epub.js paginates horizontally, regardless of the
                              // user's reading direction (which only affects tap zones
                              // and swipe interpretation in Dart).
                              direction:
                                  settings.verticalText &&
                                      settings.readingDirection ==
                                          ReaderDirection.rtl
                                  ? 'rtl'
                                  : 'ltr',
                              fontSize: settings.fontSize.round(),
                              foregroundColor: readerTheme.foregroundColor,
                              backgroundColor: readerTheme.backgroundColor,
                              customCss: readerTheme.customCss,
                              horizontalMargin: settings.horizontalPadding,
                              verticalMargin: settings.verticalPadding,
                              lineSpacing: settings.lineSpacing,
                              pageFormatEnabled: settings.pageFormatEnabled,
                              pageFormatCharactersPerLine:
                                  settings.pageFormatCharactersPerLine,
                              pageFormatLinesPerPage:
                                  settings.pageFormatLinesPerPage,
                              pageFormatIndentCharacters:
                                  settings.pageFormatIndentCharacters,
                              imageContrast: settings.imageContrast,
                              imageGamma: settings.imageGamma,
                              // When vertical text is disabled, epub.js still reads
                              // the section's original writing-mode CSS and sets axis
                              // to vertical. This flag tells the JS bridge to force
                              // the axis back to horizontal after each section loads.
                              forceHorizontalAxis: !settings.verticalText,
                              verticalTextBlocks: settings.splitVerticalText
                                  ? 2
                                  : 1,
                              scrollView: settings.scrollView,
                              expandEpubImages: settings.expandEpubImages,
                              twoPageSpread:
                                  settings.epubTwoPageSpread &&
                                  !settings.scrollView,
                              stableSpineProgress:
                                  widget.book.sourceId?.startsWith('novel:') ??
                                  false,
                              allowEpubScripts: settings.allowEpubScripts,
                              furiganaMode: settings.furiganaMode,
                              furiganaJlptLevel: settings.furiganaJlptLevel,
                              furiganaKnownKanji: wanikaniKnownKanji,
                              userFont: _userFont,
                              onUserFontFailed: _onUserFontFailed,
                              onLoaded: () {
                                if (!mounted) return;
                                _loadWatchdog?.cancel();
                                setState(() {
                                  _isLoading = false;
                                  _isEpubLoaded = true;
                                });
                                _epubController.setAutoScroll(
                                  ref.read(readerSettingsProvider).autoScroll,
                                );
                                _epubController.setPageTurnAnimation(
                                  ref
                                      .read(readerSettingsProvider)
                                      .pageTurnAnimation
                                      .name,
                                );
                                _configureAutoPageTurn();
                                if (_fontFallbackPending) {
                                  _fontFallbackPending = false;
                                  _showFontFallback();
                                }
                                // A font chosen while this viewer loaded was
                                // not sent to it.
                                if (_userFontChoice !=
                                    _fontChoice(
                                      ref.read(readerSettingsProvider),
                                    )) {
                                  _queueFontChange();
                                }
                                _restoreHighlights();
                                // Sync disableLinks setting to the JS bridge
                                final s = ref.read(readerSettingsProvider);
                                _epubController.setDisableLinks(s.disableLinks);
                                _epubController.setExpandEpubImages(
                                  s.expandEpubImages,
                                );
                              },
                              onReachedEnd: _onEpubReachedEnd,
                              onChaptersLoaded: (chapters) {
                                if (!mounted) return;
                                debugPrint(
                                  '[READER] onChaptersLoaded: ${chapters.length} '
                                  'chapters received',
                                );
                                setState(() {
                                  _chapters = _flattenChapters(chapters);
                                });
                                debugPrint(
                                  '[READER] TOC flattened to ${_chapters.length} '
                                  'entries',
                                );
                              },
                              onLocationsReady: () {
                                if (!mounted) return;
                                _locationsReady = true;
                                _maybeApplyRemoteProgress();
                                final initialProgress =
                                    widget.initialDisplayedProgress;
                                if (initialProgress != null &&
                                    !_initialDisplayedProgressApplied) {
                                  _initialDisplayedProgressApplied = true;
                                  _epubController.toDisplayedProgress(
                                    initialProgress.clamp(0.0, 1.0).toDouble(),
                                  );
                                }
                              },
                              onDisplayedProgressSeekSettled: (actualProgress) {
                                if (!mounted || !_displayedSeekInFlight) return;
                                _displayedSeekInFlight = false;
                                if (actualProgress != null &&
                                    actualProgress.isFinite) {
                                  setState(() {
                                    _progress = actualProgress
                                        .clamp(0.0, 1.0)
                                        .toDouble();
                                  });
                                  unawaited(
                                    _persistDisplayedSeekLocation(
                                      actualProgress,
                                    ),
                                  );
                                }
                                _onSeekSettled();
                              },
                              // An old bookmark only matches once the section's
                              // furigana is in (see _bookmarkAtCfi).
                              onFuriganaApplied: () {
                                if (mounted) _checkBookmarkState();
                              },
                              onRelocated: (location) {
                                if (!mounted) return;

                                // Auto-turn waits for the EPUB relocation to
                                // settle before scheduling another page. Without
                                // this, a slow section render could queue turns.
                                _autoPageTurnWatchdog?.cancel();
                                _autoPageTurnWatchdog = null;
                                _autoPageTurnInFlight = false;

                                if (!_displayedSeekInFlight) _onSeekSettled();

                                final displayedPage = location.displayedPage;
                                final displayedTotal = location.displayedTotal;
                                final pageProgress =
                                    displayedPage != null &&
                                        displayedPage >= 1 &&
                                        displayedTotal != null &&
                                        displayedTotal >= 1
                                    ? (displayedTotal <= 1
                                          ? 0.0
                                          : ((displayedPage - 1) /
                                                    (displayedTotal - 1))
                                                .clamp(0.0, 1.0))
                                    : null;
                                final spineIndex = location.displayedSpineIndex;
                                final spineCount = location.displayedSpineCount;
                                final wholeBookPageProgress =
                                    pageProgress != null &&
                                        spineIndex != null &&
                                        spineCount != null &&
                                        spineCount > 0
                                    ? ((spineIndex + pageProgress) / spineCount)
                                          .clamp(0.0, 1.0)
                                    : null;
                                final localProgress =
                                    widget.progressFromDisplayedPage &&
                                        wholeBookPageProgress != null
                                    ? wholeBookPageProgress
                                    : location.progress.clamp(0.0, 1.0);
                                final normalizedProgress = localProgress
                                    .clamp(0.0, 1.0)
                                    .toDouble();
                                // Only trust progress values after epub.js has
                                // generated locations; before that, percentage is 0.
                                if (_locationsReady &&
                                    !_displayedSeekInFlight) {
                                  setState(
                                    () => _progress = normalizedProgress,
                                  );
                                }

                                final cfi = location.startCfi.trim();
                                if (_isEpubCfi(cfi)) {
                                  _currentCfi = cfi;
                                  // Mid-scrub relocations (another seek already in
                                  // flight) skip the bookmark lookup; the final one
                                  // runs it.
                                  if (!_seekInFlight) _checkBookmarkState();
                                  // A newer server position is about to be jumped
                                  // to; saving this (restore) location would write
                                  // stale progress over the applied remote state.
                                  if (_pendingRemoteProgress == null &&
                                      !_displayedSeekInFlight) {
                                    _progressPersistence.queueSave(
                                      cfi,
                                      _locationsReady
                                          ? _novelOverallProgress(
                                              normalizedProgress,
                                            )
                                          : _progress,
                                      href: location.href,
                                      hrefProgression: location.hrefProgression,
                                    );
                                  }
                                }
                              },
                              onPageKey: _onPageKey,
                              onSearchProgress: _search.onProgress,
                              onPageCharacters: (count, pageKey, screens) {
                                _sessionTracker
                                  ..recordCharactersRead(
                                    count,
                                    pageKey: pageKey,
                                  )
                                  ..recordScreensScrolled(screens);
                              },
                              onSelection: (selection) {
                                _hasActiveSelection = true;
                                if (selection.text.isNotEmpty &&
                                    selection.cfi.isNotEmpty) {
                                  setState(() {
                                    _selectionData = selection;
                                  });
                                }
                              },
                              onSelectionCleared: () {
                                _hasActiveSelection = false;
                                setState(() {
                                  _selectionData = null;
                                });
                              },
                              onTouchDown: (x, y, edges) {
                                _touchDown = (
                                  x: x.clamp(0.0, 1.0),
                                  y: y.clamp(0.0, 1.0),
                                  edges: edges,
                                );
                                debugPrint(
                                  '[READER] touchDown stored '
                                  'x=${x.toStringAsFixed(3)} '
                                  'y=${y.toStringAsFixed(3)}',
                                );
                              },
                              onTouchCancelled: () {
                                _touchDown = null;
                              },
                              onTouchUp:
                                  (
                                    x,
                                    y,
                                    inTopOrBottomMargin,
                                    scrolledStrip,
                                    image,
                                  ) {
                                    _handleTouchUp(
                                      x,
                                      y,
                                      inTopOrBottomMargin,
                                      scrolledStrip,
                                      image,
                                      settings.scrollView,
                                      settings.readingDirection,
                                      settings.swipeSensitivity,
                                    );
                                  },
                              onImageLongPressed: (image) {
                                // The bridge swallows the press's lift: drop
                                // its touchDown too.
                                _touchDown = null;
                                unawaited(_openImageZoom(image));
                              },
                              onImagePinched: (image, scale) {
                                _touchDown = null;
                                unawaited(
                                  _openImageZoom(image, initialScale: scale),
                                );
                              },
                              onContentPinched: _onContentPinched,
                              onSentenceSelected: (selection) {
                                if (!mounted) return;
                                _hasActiveSelection = true;
                                setState(() {
                                  _selectionData = selection;
                                });
                                AppHaptics.medium();
                              },
                              onWordTapped:
                                  (
                                    surroundingText,
                                    charOffset,
                                    blockCharOffset,
                                    tappedChar,
                                    x,
                                    y,
                                  ) {
                                    _handleWordTapped(
                                      surroundingText,
                                      charOffset,
                                      blockCharOffset,
                                      tappedChar,
                                      x,
                                      y,
                                      settings.readingDirection,
                                      settings.swipeSensitivity,
                                    );
                                  },
                              onHighlightPressed: (cfiRange, x, y) {
                                if (_consumeSwipe(
                                  x,
                                  y,
                                  settings.readingDirection,
                                  settings.swipeSensitivity,
                                )) {
                                  return;
                                }
                                _showHighlightDetails(cfiRange);
                              },
                              onLoadError: _onLoadError,
                              onRendererGone: _onRendererGone,
                            ),
                          ),
                        ),
                      if (_isLoading)
                        _buildLoadingOverlay(
                          context,
                          readerTheme.backgroundColor,
                        ),
                      if (_showControls &&
                          !_isLoading &&
                          !settings.toolbarBelowProgress)
                        Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          child: _buildTopBar(),
                        ),
                      if (_showControls && !_isLoading)
                        Positioned(
                          bottom: 0,
                          left: 0,
                          right: 0,
                          child: settings.toolbarBelowProgress
                              ? Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    MediaQuery.removePadding(
                                      context: context,
                                      removeBottom: true,
                                      child: _buildBottomBar(settings),
                                    ),
                                    _buildTopBar(atTop: false),
                                  ],
                                )
                              : _buildBottomBar(settings),
                        ),
                      // Highlight speed-dial FAB — appears when text is selected
                      if (_selectionData != null)
                        _HighlightSpeedDial(
                          isLocked: false,
                          onColorSelected: (color) => _createHighlight(
                            _selectionData!.cfi,
                            _selectionData!.text,
                            color,
                          ),
                          onAddNote: () => _createHighlightWithNote(
                            _selectionData!.cfi,
                            _selectionData!.text,
                          ),
                          onLockedTap: () {},
                          onExpandToSentence: () {
                            _epubController.expandToSentence();
                            AppHaptics.medium();
                          },
                        ),
                    ],
                  ),
                ),
              ),
      ),
    );
  }

  Future<void> _loadEpubData() async {
    await _deleteLinkedEpubTemporary();
    setState(() {
      _isLoading = true;
      _isEpubLoaded = false;
      _hasRestoredHighlights = false;
      _locationsReady = false;
      _errorMessage = null;
      _chapters = const [];
      _progress = 0;
      _epubPath = null;
    });

    try {
      final epubPath = await _epubFileResolver.resolveLocalEpubPath(
        widget.book.filePath,
      );
      final safReference = SafBookReference.decode(widget.book.filePath);
      final externalReference = ExternalBookReference.decode(
        widget.book.filePath,
      );
      if (safReference != null ||
          (externalReference != null &&
              (p.extension(externalReference.path).toLowerCase() == '.txt' ||
                  isKindleBookPath(externalReference.path)))) {
        _linkedEpubTemporaryPath = epubPath;
      }
      if (!mounted) {
        await _deleteLinkedEpubTemporary();
        return;
      }

      final latestBook = await ref
          .read(readerBookRepositoryProvider)
          .getBookById(widget.book.id);
      if (!mounted) return;

      final savedProgress = latestBook?.lastReadCfi ?? widget.book.lastReadCfi;
      final initialCfi = readerStartCfi(widget.initialCfi, savedProgress);

      // Re-parse legacy books without language metadata to detect language.
      // hasVerticalCss doubles as the "parsed by this app version" marker:
      // language can legitimately stay null (OPF without dc:language), so
      // without it these books would re-parse on every open.
      if (widget.book.language == null && widget.book.hasVerticalCss == null) {
        try {
          // compute(): the parse inflates stylesheet/content entries for the
          // vertical-CSS sniff — keep that off the UI isolate.
          final metadata = await compute(
            EpubParser.parseMetadataOnly,
            epubPath,
          );
          if (!mounted) return;
          _bookLanguage = metadata.language;
          // Backfill the database so subsequent opens skip re-parsing.
          unawaited(
            ref
                .read(readerBookRepositoryProvider)
                .backfillLanguage(
                  widget.book.id,
                  language: metadata.language,
                  pageProgressionDirection: metadata.pageProgressionDirection,
                  primaryWritingMode: metadata.primaryWritingMode,
                  hasVerticalCss: metadata.hasVerticalCss,
                ),
          );
          // Re-apply book defaults with the detected language, keeping the
          // book's own settings as initState applied them.
          ref
              .read(readerSettingsProvider.notifier)
              .applyBookDefaults(
                bookId: widget.book.id,
                language: metadata.language,
                pageProgressionDirection: metadata.pageProgressionDirection,
                primaryWritingMode: metadata.primaryWritingMode,
                hasVerticalCss: metadata.hasVerticalCss,
                overrideVerticalText: widget.book.overrideVerticalText,
                overrideReadingDirection: widget.book.overrideReadingDirection,
                overrideFuriganaMode: widget.book.furiganaMode,
              );
        } catch (_) {
          // Best effort — continue with null language (assumes Japanese).
        }
      }

      if (!mounted) return;

      final fontChoice = _fontChoice(ref.read(readerSettingsProvider));
      final userFont = await ref
          .read(userFontStoreProvider)
          .fileFor(fontChoice);
      if (!mounted) return;

      // The viewer streams the book from disk itself; only the path is kept.
      setState(() {
        _epubPath = epubPath;
        _userFontChoice = fontChoice;
        _fontFallbackPending = fontChoice != null && userFont == null;
        _userFont = userFont == null
            ? null
            : (file: userFont, family: _nextUserFontFamily());
        _initialCfi = initialCfi;
        _progress = widget.progressFromDisplayedPage
            ? 0.0
            : latestBook?.readProgress ?? widget.book.readProgress;
        _viewerEpoch += 1;
      });

      _loadWatchdog?.cancel();
      _loadWatchdog = Timer(_kReaderLoadTimeout, () {
        if (!mounted || !_isLoading) return;
        setState(() {
          _isLoading = false;
          _errorMessage = context.l10n.readerLoadTimeout;
        });
      });
    } catch (error) {
      if (!mounted) return;
      _loadWatchdog?.cancel();
      setState(() {
        _isLoading = false;
        _errorMessage = context.l10n.readerFailedToLoad(
          details: error.toString(),
        );
      });
    }
  }

  Future<void> _deleteLinkedEpubTemporary() async {
    await _deleteLinkedZoomDirectory();
    final path = _linkedEpubTemporaryPath;
    _linkedEpubTemporaryPath = null;
    if (path == null) return;
    try {
      await File(path).delete();
    } catch (_) {
      // The OS may already have cleared this cache file.
    }
  }

  Future<void> _deleteLinkedZoomDirectory() async {
    final directory = _linkedZoomDirectory;
    _linkedZoomDirectory = null;
    _linkedZoomDirectoryFuture = null;
    if (directory == null) return;
    try {
      await Directory(directory).delete(recursive: true);
    } catch (_) {
      // The OS may already have cleared this cache directory.
    }
  }

  Future<String> _epubImageContentDirectory() async {
    if (await Directory(widget.book.filePath).exists()) {
      return widget.book.filePath;
    }
    final existing = _linkedZoomDirectoryFuture;
    if (existing != null) return existing;
    final epubPath = _epubPath;
    if (epubPath == null) throw StateError('The EPUB source is not ready.');
    final future = () async {
      final temporary = await getTemporaryDirectory();
      final directory = p.join(
        temporary.path,
        'linked_zoom_' +
            widget.book.id.toString() +
            '_' +
            DateTime.now().microsecondsSinceEpoch.toString(),
      );
      _linkedZoomDirectory = directory;
      await Directory(directory).create(recursive: true);
      try {
        await compute(_parseEpubForLinkedZoom, (epubPath, directory));
        return directory;
      } catch (_) {
        await _deleteLinkedZoomDirectory();
        rethrow;
      }
    }();
    _linkedZoomDirectoryFuture = future;
    return future;
  }

  /// The added font [s] asks for, by file name; null for a built-in font.
  String? _fontChoice(ReaderSettings s) =>
      s.fontFamily == ReaderFontFamily.custom ? s.customFontFile : null;

  // A new name per transfer, so two added fonts never collide in a chapter.
  String _nextUserFontFamily() => 'mekuru-user-font-${++_userFontGeneration}';

  ReaderTheme _readerTheme(ReaderSettings s) => buildReaderTheme(
    settings: s,
    userFontFamily: _userFont?.family,
    pureBlack: ref.read(pureBlackProvider),
  );

  void _pushTheme(ReaderSettings s) {
    final theme = _readerTheme(s);
    _epubController.updateTheme(
      foregroundColor: theme.foregroundColor,
      customCss: theme.customCss,
    );
    _epubController.setBodyBackground(theme.backgroundColor);
  }

  /// Queues a font change made while the book is open. Changes run one at
  /// a time (two transfers would interleave in the bridge's one buffer),
  /// and a change that a newer one superseded before it started is skipped.
  void _queueFontChange() {
    final token = ++_fontChangeToken;
    _fontChange = _fontChange
        .then((_) => token == _fontChangeToken ? _applyFontChange() : null)
        .catchError((Object error) {
          debugPrint('[READER] font change failed: $error');
        });
  }

  /// Sends the chosen added font (if any), then re-themes and re-lays out
  /// at the current position.
  Future<void> _applyFontChange() async {
    final choice = _fontChoice(ref.read(readerSettingsProvider));
    final file = await ref.read(userFontStoreProvider).fileFor(choice);
    UserFontSend? font;
    if (file != null) {
      font = (file: file, family: _nextUserFontFamily());
      if (!await _epubController.applyUserFont(file, font.family)) font = null;
    }
    if (!mounted) return;
    if (choice != null && font == null) _showFontFallback();
    _userFontChoice = choice;
    _showFont(font);
  }

  /// Re-themes with [font] (null: the book's own fonts) and re-lays out at
  /// the current position, so highlights follow the new glyph metrics.
  void _showFont(UserFontSend? font) {
    if (font == null) _epubController.clearUserFont();
    _userFont = font;
    final settings = ref.read(readerSettingsProvider);
    _pushTheme(settings);
    _epubController.setFontSize(settings.fontSize);
  }

  /// The chosen added font's file is gone (removed outside Mekuru, or a
  /// backup from another phone), so the book's own fonts show.
  void _showFontFallback() {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(context.l10n.readerUserFontFailed)));
  }

  /// The bridge could not read the added font [family]: show the book's own
  /// fonts, as the message says, and say so once per reader session.
  void _onUserFontFailed(String? family) {
    if (!mounted) return;
    final font = _userFont;
    // A late failure of a font already replaced changes nothing.
    if (font == null || (family != null && family != font.family)) return;
    _showFont(null);
    if (_userFontFailureShown) return;
    _userFontFailureShown = true;
    // A dialog, not a snack bar: the quick-settings sheet the font was
    // chosen from would cover one.
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        content: Text(dialogContext.l10n.readerUserFontFailed),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(dialogContext.l10n.commonOk),
          ),
        ],
      ),
    );
  }

  Future<void> _openAllReaderSettings() async {
    _suppressViewerRebuilds = true;
    await setReaderSystemBarsVisible(true);
    if (!mounted) return;
    await Navigator.of(context).push(
      namedRoute('reading_settings', (_) => const ReadingSettingsScreen()),
    );
    _suppressViewerRebuilds = false;
    if (!mounted) return;
    unawaited(setReaderSystemBarsVisible(_showControls));
    if (_viewerRebuildDeferred) {
      _viewerRebuildDeferred = false;
      unawaited(_rebuildViewerForDirectionChange());
    }
  }

  Future<void> _rebuildViewerForDirectionChange() async {
    if (_isRebuildingForDirection || !_isEpubLoaded || _epubPath == null) {
      return;
    }

    _isRebuildingForDirection = true;
    final settings = ref.read(readerSettingsProvider);
    final epubDir =
        settings.verticalText &&
            settings.readingDirection == ReaderDirection.rtl
        ? 'rtl'
        : 'ltr';
    debugPrint(
      '[READER] rebuilding viewer for direction change: '
      'epubDir=$epubDir '
      'readerDir=${settings.readingDirection} '
      'vertical=${settings.verticalText}',
    );
    try {
      // A font still being sent must finish first: once the new viewer
      // attaches, the rest of the transfer would go to it. The chain never
      // fails (_queueFontChange catches).
      await _fontChange;
      String? currentCfi;
      try {
        final location = await _epubController.getCurrentLocation();
        if (_isEpubCfi(location.startCfi)) {
          currentCfi = location.startCfi;
        }
      } catch (_) {
        // Best effort only.
      }

      if (!mounted) return;
      // The new viewer has no search running; reopening the search sheet
      // runs it again.
      _search.markInterrupted();
      setState(() {
        _initialCfi = currentCfi ?? _initialCfi;
        _isLoading = true;
        _isEpubLoaded = false;
        _hasRestoredHighlights = false;
        // The fresh viewer must regenerate locations; until then its
        // relocations report progress 0, which a stale true here would let
        // overwrite (and persist over) the real progress.
        _locationsReady = false;
        _viewerEpoch += 1;
      });
    } finally {
      _isRebuildingForDirection = false;
    }
  }

  void _onLoadError(String description) {
    if (!mounted) return;
    // Terminal outcome: without this the load watchdog stays armed and
    // overwrites the real error with a bogus timeout message.
    _loadWatchdog?.cancel();
    setState(() {
      _isLoading = false;
      _errorMessage = context.l10n.readerFailedToLoadContent(
        details: description,
      );
    });
  }

  /// The WebView's renderer died (killed for memory, or crashed) and took
  /// the page with it. A book that had loaded comes back at the page it
  /// showed; one still loading offers Retry, so a book that crashes the
  /// renderer cannot loop.
  void _onRendererGone() {
    if (!mounted) return;
    if (!_isEpubLoaded) {
      _onLoadError('The web view stopped.');
      return;
    }
    if (_isEpubCfi(_currentCfi)) _initialCfi = _currentCfi;
    _rendererGone = true;
    // Now, not at the rebuild: that waits for an open search sheet to close.
    _search.markInterrupted();
    _rebuildIfRendererGone();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _rebuildIfRendererGone();
  }

  /// Builds the new viewer once no other route covers the reader: one built
  /// under a route never finishes loading (see [_suppressViewerRebuilds]).
  /// Reading isCurrent here brings its change to [didChangeDependencies].
  void _rebuildIfRendererGone() {
    if (!_rendererGone || !(ModalRoute.isCurrentOf(context) ?? true)) return;
    _rendererGone = false;
    unawaited(_rebuildViewerForDirectionChange());
  }

  /// A long press or a double tap on [image] opens it full screen.
  Future<void> _openImageZoom(
    EpubImageRef image, {
    double initialScale = 1,
    bool openBubbleMagnifier = false,
  }) async {
    _openingImage = true;
    try {
      final contentPath = await _epubImageContentDirectory();
      final images = await compute(epubZoomImagesJob, (
        contentPath,
        image.href,
        image.index,
        ref.read(readerSettingsProvider).readingDirection ==
            ReaderDirection.rtl,
        image.imageHref,
      ));
      if (images == null || images.isEmpty || !mounted) {
        if (openBubbleMagnifier && mounted) {
          _showReaderMessage(context.l10n.readerEpubBubbleNoImage);
        }
        return;
      }
      final imageSettings = ref.read(readerSettingsProvider);
      if (openBubbleMagnifier) {
        await _openEpubBubbleMagnifier(
          images,
          imageContrast: imageSettings.imageContrast,
          imageGamma: imageSettings.imageGamma,
        );
        return;
      }
      await Navigator.of(context).push(
        namedRoute(
          'epub_image_zoom',
          (_) => EpubImageZoomView(
            images: images,
            initialScale: initialScale,
            imageContrast: imageSettings.imageContrast,
            imageGamma: imageSettings.imageGamma,
            onBubbleMagnifier: () => _openEpubBubbleMagnifier(
              images,
              imageContrast: imageSettings.imageContrast,
              imageGamma: imageSettings.imageGamma,
            ),
          ),
          fullscreenDialog: true,
        ),
      );
    } finally {
      _openingImage = false;
    }
  }

  /// Runs the EPUB image-page magnifier directly from quick settings. It
  /// finds a visible image in the current EPUB section, extracts that image
  /// from the source book, and sends only the image to on-device OCR.
  Future<void> _openCurrentEpubBubbleMagnifier() async {
    if (!_isEpubLoaded || _openingImage) return;
    try {
      final images = await _epubController.getVisibleImageRefs();
      if (!mounted) return;
      if (images.isEmpty) {
        _showReaderMessage(context.l10n.readerEpubBubbleNoImage);
        return;
      }
      await _openImageZoom(images.first, openBubbleMagnifier: true);
    } catch (error) {
      if (mounted) {
        _showReaderMessage(
          context.l10n.commonErrorWithDetails(details: '$error'),
        );
      }
    }
  }

  /// Runs local OCR only on the image page(s) opened from this EPUB, then
  /// reuses the manga bubble magnifier UI to crop and enlarge each speech
  /// bubble from the source pixels. EPUB reflow text is never sent to OCR.
  /// Android uses the already-installed on-device OCR
  /// pack; iOS uses Apple's on-device Vision API. No image is uploaded.
  Future<void> _openEpubBubbleMagnifier(
    List<ZoomImage> sourceImages, {
    required double imageContrast,
    required double imageGamma,
  }) async {
    if (!mounted || sourceImages.isEmpty) return;

    final isAndroid = defaultTargetPlatform == TargetPlatform.android;
    if (isAndroid) {
      final model = await LocalMangaOcr.modelState();
      if (!mounted) return;
      if (!model.supported) {
        _showReaderMessage(context.l10n.localOcrUnsupported);
        return;
      }
      if (!model.installed) {
        final openDownloads = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(dialogContext.l10n.proFeatureLocalOcrTitle),
            content: Text(dialogContext.l10n.localOcrModelsMissingBody),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: Text(dialogContext.l10n.commonCancel),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: Text(dialogContext.l10n.commonOpenDownloads),
              ),
            ],
          ),
        );
        if (openDownloads == true && mounted) {
          await Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const DownloadsScreen()),
          );
        }
        return;
      }
    } else if (defaultTargetPlatform != TargetPlatform.iOS) {
      _showReaderMessage(context.l10n.localOcrUnsupported);
      return;
    }

    String? workPath;
    String? jobId;
    var progressDialogOpen = false;
    var jobCompleted = false;
    final progress = ValueNotifier<double?>(null);
    Future<void>? progressDialog;
    try {
      final temporary = await getTemporaryDirectory();
      workPath = p.join(
        temporary.path,
        'epub_bubble_${widget.book.id}_${DateTime.now().microsecondsSinceEpoch}',
      );
      final imagesDir = Directory(p.join(workPath, 'images'));
      await imagesDir.create(recursive: true);

      final pages = <MokuroPage>[];
      for (var index = 0; index < sourceImages.length; index++) {
        final source = File(sourceImages[index].path);
        if (!await source.exists() ||
            await source.length() > 128 * 1024 * 1024) {
          throw const FileSystemException(
            'EPUB image is missing or too large.',
          );
        }
        final extension = p.extension(source.path).toLowerCase();
        final name =
            'page_${(index + 1).toString().padLeft(3, '0')}'
            '${extension.isEmpty ? '.img' : extension}';
        await source.copy(p.join(imagesDir.path, name));
        final image = sourceImages[index];
        pages.add(
          MokuroPage(
            pageIndex: index,
            imageFileName: name,
            imgWidth: image.width,
            imgHeight: image.height,
            blocks: const [],
          ),
        );
      }

      var manga = MokuroBook(
        title: widget.book.title,
        imageDirPath: imagesDir.path,
        pages: pages,
      );
      final cachePath = p.join(workPath, mangaPagesCacheFileName);
      final cacheFile = File(cachePath);
      await cacheFile.writeAsString(jsonEncode(manga.toJson()), flush: true);

      if (isAndroid) {
        await ref.read(localOcrClientProvider).requestNotifications();
        if (!mounted) return;
        final temporaryBookId = DateTime.now().microsecondsSinceEpoch;
        final job = await LocalMangaOcr.start(
          OcrJobSpec(
            bookId: temporaryBookId,
            title: widget.book.title,
            cachePath: cachePath,
            pages: List.generate(pages.length, (index) => index),
          ),
        );
        jobId = job.id;
        if (!mounted) return;
        progressDialogOpen = true;
        progressDialog = showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (dialogContext) => AlertDialog(
            content: ValueListenableBuilder<double?>(
              valueListenable: progress,
              builder: (context, fraction, _) => Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(context.l10n.localOcrRecognizing),
                  const SizedBox(height: 16),
                  LinearProgressIndicator(value: fraction),
                ],
              ),
            ),
          ),
        );
        unawaited(progressDialog);

        final deadline = DateTime.now().add(const Duration(minutes: 5));
        while (DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 750));
          final jobs = await LocalMangaOcr.jobs();
          final current = jobs.where((candidate) => candidate.id == job.id);
          if (current.isEmpty) continue;
          final state = current.last;
          progress.value = state.fraction;
          if (state.status == 'completed' ||
              state.status == 'completedWithErrors') {
            break;
          }
          if (state.status == 'failed' ||
              state.status == 'cancelled' ||
              state.status == 'paused') {
            throw StateError(state.reason ?? state.status);
          }
        }
        final jobs = await LocalMangaOcr.jobs();
        final terminal = jobs.where((candidate) => candidate.id == job.id);
        if (terminal.isEmpty ||
            !{
              'completed',
              'completedWithErrors',
            }.contains(terminal.last.status)) {
          throw TimeoutException('EPUB image OCR did not finish.');
        }
        jobCompleted = true;
        manga = MokuroBook.fromJson(
          jsonDecode(await cacheFile.readAsString()) as Map<String, dynamic>,
        );
      } else {
        final recognizedPages = <MokuroPage>[];
        for (final page in pages) {
          final bytes = await File(
            p.join(imagesDir.path, page.imageFileName),
          ).readAsBytes();
          final result = await recognizePageWithVision(
            bytes,
            page.imageFileName,
          );
          recognizedPages.add(
            page.copyWith(
              imgWidth: result.imgWidth,
              imgHeight: result.imgHeight,
              blocks: result.blocks,
              ocr: const {'completed': true, 'source': 'vision'},
            ),
          );
        }
        manga = manga.copyWith(
          pages: recognizedPages,
          ocrCompleted: true,
          ocrSource: 'on_device',
        );
      }

      if (progressDialogOpen && mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        progressDialogOpen = false;
        await progressDialog;
      }
      if (mounted) {
        await showMangaBubbleMagnifier(
          context,
          manga,
          List.generate(manga.pages.length, (index) => index),
          imageContrast: imageContrast,
          imageGamma: imageGamma,
        );
      }
    } catch (error) {
      if (mounted) {
        _showReaderMessage(
          context.l10n.commonErrorWithDetails(details: error.toString()),
        );
      }
    } finally {
      if (jobId != null) {
        try {
          if (!jobCompleted) await LocalMangaOcr.cancel(jobId);
          await LocalMangaOcr.dismiss(jobId);
        } catch (_) {
          // Best effort cleanup for the temporary OCR job.
        }
      }
      if (progressDialogOpen && mounted) {
        Navigator.of(context, rootNavigator: true).pop();
      }
      progress.dispose();
      if (workPath != null) {
        try {
          await Directory(workPath).delete(recursive: true);
        } catch (_) {
          // Temporary OCR images and cache can be removed later by the OS.
        }
      }
    }
  }

  void _showReaderMessage(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  /// Opens [_tappedImage] on the second tap of a double tap. That tap is
  /// taken from Flutter's pointer events: on iOS it never reaches the page
  /// (a touch that closely follows a tap is dropped before WebKit), so the
  /// bridge cannot report it. On iOS the bridge also reports a tap before
  /// Flutter routes its pointer down, so the held tap's own down is only
  /// told apart from a second tap by the time since the previous lift.
  void _onPointer(PointerEvent event) {
    if (event is PointerDownEvent) {
      final last = _lastPointerUp;
      final second =
          (_imageTap?.isActive ?? false) &&
          last != null &&
          event.timeStamp - last.time <= kDoubleTapTimeout &&
          (event.position - last.position).distance <= kDoubleTapSlop;
      _secondTapDown = second ? event.position : null;
      if (second) _imageTap!.cancel();
    } else if (event is PointerUpEvent) {
      _lastPointerUp = (position: event.position, time: event.timeStamp);
      final down = _secondTapDown;
      final image = _tappedImage;
      _secondTapDown = null;
      if (down != null &&
          image != null &&
          (event.position - down).distance < kTouchSlop) {
        unawaited(_openImageZoom(image));
      }
    } else if (event is PointerCancelEvent) {
      _secondTapDown = null;
    }
  }

  void _handleTouchUp(
    double x,
    double y,
    bool inTopOrBottomMargin,
    bool scrolledStrip,
    EpubImageRef? image,
    bool scrollView,
    ReaderDirection readingDirection,
    double swipeSensitivity,
  ) {
    // Any lift settles a held image tap.
    _imageTap?.cancel();
    // On Android the page also sees the second tap of the double tap that
    // opened the image.
    if (_openingImage) {
      _touchDown = null;
      return;
    }
    if (_hasActiveSelection) {
      debugPrint('[READER] touchUp ignored — active selection');
      _touchDown = null;
      return;
    }
    if (_touchDown == null) {
      debugPrint('[READER] touchUp ignored — no matching touchDown');
      return;
    }
    if (_consumeSwipe(x, y, readingDirection, swipeSensitivity)) return;
    if (scrolledStrip) {
      debugPrint('[READER] touchUp: short drag that scrolled the strip');
      return;
    }

    // This is a tap — use tap position for zone-based navigation.
    final upX = x.clamp(0.0, 1.0);
    final upY = y.clamp(0.0, 1.0);
    final intent = resolveTapIntent(
      normalizedX: upX,
      normalizedY: upY,
      readingDirection: readingDirection,
      inTopOrBottomMargin: inTopOrBottomMargin,
      scrollView: scrollView,
    );
    debugPrint(
      '[READER] TAP detected: x=${upX.toStringAsFixed(3)} '
      'intent=$intent',
    );
    // Edge taps on an image still turn the page at once.
    if (image != null && intent == ReaderNavigationIntent.toggleControls) {
      _tappedImage = image;
      _imageTap = Timer(
        kDoubleTapTimeout,
        () => _executeNavigationIntent(intent),
      );
      return;
    }
    _executeNavigationIntent(intent);
  }

  /// Ends the pending touch that just lifted at ([x], [y]). If it was a
  /// swipe, acts on it and returns true; a tap (or no touch-down) returns
  /// false for the caller to handle.
  bool _consumeSwipe(
    double x,
    double y,
    ReaderDirection readingDirection,
    double swipeSensitivity,
  ) {
    final down = _touchDown;
    _touchDown = null;
    if (down == null) return false;
    final dx = x.clamp(0.0, 1.0) - down.x;
    final gesture = classifyGesture(
      downX: down.x,
      upX: x.clamp(0.0, 1.0),
      downY: down.y,
      upY: y.clamp(0.0, 1.0),
      swipeThreshold: swipeSensitivity,
    );
    final edges = down.edges;
    if (gesture != GestureType.tap && edges != null) {
      // Scroll view: the drag already scrolled the strip natively.
      final intent = resolveScrollViewSwipe(
        gesture: gesture,
        towardRight: dx > 0,
        edges: edges,
      );
      debugPrint(
        '[READER] scroll-view drag: $gesture atStart=${edges.atStart} '
        'atEnd=${edges.atEnd} intent=$intent',
      );
      _executeNavigationIntent(intent);
      return true;
    }
    switch (gesture) {
      case GestureType.tap:
        return false;
      case GestureType.verticalSwipeDown:
        debugPrint('[READER] SWIPE DOWN detected — showing controls');
        _setControlsVisible(true);
      case GestureType.verticalSwipeUp:
        // Swipe up — dismiss controls only if they are showing.
        if (_showControls) {
          debugPrint('[READER] SWIPE UP detected — hiding controls');
          _setControlsVisible(false);
        }
      case GestureType.horizontalSwipe:
        final intent = intentForHorizontalSwipe(
          towardRight: dx > 0,
          readingDirection: readingDirection,
        );
        debugPrint(
          '[READER] SWIPE detected: dx=${dx.toStringAsFixed(3)} '
          'direction=${dx > 0 ? "right" : "left"} '
          'intent=$intent',
        );
        _executeNavigationIntent(intent);
    }
    return true;
  }

  Future<void> _handleWordTapped(
    String surroundingText,
    int charOffset,
    int blockCharOffset,
    String tappedChar,
    double x,
    double y,
    ReaderDirection readingDirection,
    double swipeSensitivity,
  ) async {
    // Check if this was actually a swipe (finger moved far from start)
    if (_consumeSwipe(x, y, readingDirection, swipeSensitivity)) {
      debugPrint('[READER] wordTapped was actually a swipe');
      return;
    }

    // It's a tap on text — identify the word via MeCab and show lookup
    final mecab = ref.read(mecabServiceProvider);
    final identification = mecab.identifyWordWithContext(
      surroundingText,
      charOffset,
    );
    if (identification == null) {
      debugPrint(
        '[READER] wordTapped but MeCab could not identify word '
        '(offset=$charOffset)',
      );
      // The dictionary is still loading, or failed to load. Surface that
      // instead of leaving the tap looking broken.
      if (!mecab.isInitialized &&
          mounted &&
          !ref.read(readerSettingsProvider).hideDictionaryUnavailableOnTap) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              mecab.initError != null
                  ? context.l10n.readerDictionaryUnavailable
                  : context.l10n.readerDictionaryLoading,
            ),
            duration: const Duration(seconds: 2),
          ),
        );
      }
      return;
    }

    // Try to find a longer compound word match in the dictionary.
    final resolver = ref.read(compoundWordResolverProvider);
    final compound = await resolver.resolve(identification);

    debugPrint('[READER] wordTapped resolved: tokens=${compound.tokenCount}');

    if (!mounted) return;

    // Highlight the resolved word in the EPUB.
    // Compute the word's start offset in block-relative coordinates:
    // blockCharOffset is where the tapped char is in the block,
    // charOffset is where it is in the (possibly trimmed) surrounding text,
    // tokenStartOffset is where the token starts in the surrounding text.
    final blockWordStart =
        blockCharOffset - charOffset + compound.tokenStartOffset;
    _epubController.highlightWord(blockWordStart, compound.surfaceForm.length);

    _showLookupSheet(
      WordLookupResult(
        surfaceForm: compound.surfaceForm,
        dictionaryForm: compound.dictionaryForm,
        reading: compound.reading,
        sentenceContext: compound.sentenceContext,
        tokenStartOffset: compound.tokenStartOffset,
      ),
      y.clamp(0.0, 1.0),
    );
  }

  /// Whether the lookup sheet slides in and out (off for e-reader displays,
  /// and in Low RAM mode, which leaves the setting itself alone).
  bool get _animateLookupSheet =>
      ref.read(readerSettingsProvider).readerAnimations &&
      !ref.read(lowRamModeProvider);

  void _showLookupSheet(WordLookupResult result, double normalizedY) {
    _setControlsVisible(false);

    final showAtTop = normalizedY > 0.5;

    void onDismissed() {
      _epubController.clearWordHighlight();
    }

    if (showAtTop) {
      _showTopSheet(result).then((_) => onDismissed());
    } else {
      showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        sheetAnimationStyle: _animateLookupSheet
            ? null
            : AnimationStyle.noAnimation,
        builder: (context) => LookupSheet(
          selectedText: result.dictionaryForm,
          surfaceForm: result.surfaceForm,
          sentenceContext: result.sentenceContext,
          saveSource: 'epub',
          onLookupResolved: _recordLookupResolved,
          onWordSaved: _sessionTracker.recordWordSaved,
        ),
      ).then((_) => onDismissed());
    }
  }

  Future<void> _showTopSheet(WordLookupResult result) {
    return showGeneralDialog(
      context: context,
      barrierDismissible: true,
      barrierLabel: context.l10n.readerDismiss,
      barrierColor: Colors.black54,
      transitionDuration: _animateLookupSheet
          ? const Duration(milliseconds: 300)
          : Duration.zero,
      pageBuilder: (context, animation, secondaryAnimation) {
        return Align(
          alignment: Alignment.topCenter,
          child: Material(
            color: Colors.transparent,
            child: LookupSheet(
              selectedText: result.dictionaryForm,
              surfaceForm: result.surfaceForm,
              sentenceContext: result.sentenceContext,
              saveSource: 'epub',
              onLookupResolved: _recordLookupResolved,
              onWordSaved: _sessionTracker.recordWordSaved,
              showAtTop: true,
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

  void _executeNavigationIntent(ReaderNavigationIntent intent) {
    debugPrint('[READER] executing intent: $intent');
    switch (intent) {
      case ReaderNavigationIntent.none:
        return;
      case ReaderNavigationIntent.toggleControls:
        _setControlsVisible(!_showControls);
        return;
      case ReaderNavigationIntent.goForward:
        _goForward();
        return;
      case ReaderNavigationIntent.goBackward:
        _goBackward();
        return;
    }
  }

  /// A page-turn key the book page received itself (see
  /// [CustomEpubViewer.onPageKey]). A sheet or dialog over the reader holds
  /// the focus while it is open, and then owns the keys.
  void _onPageKey(String key, bool shift) {
    final logicalKey = domPageTurnKeys[key];
    if (logicalKey == null || !_keyFocus.hasFocus) return;
    _executeNavigationIntent(
      readerKeyIntent(
        logicalKey,
        direction: ref.read(readerSettingsProvider).readingDirection,
        volumeKeys: VolumeKeyPageTurn.off,
        shift: shift,
      ),
    );
  }

  void _configureAutoPageTurn() {
    _autoPageTurnTimer?.cancel();
    _autoPageTurnWatchdog?.cancel();
    _autoPageTurnWatchdog = null;
    _autoPageTurnInFlight = false;
    _autoPageTurnTimer = null;
    if (!mounted) return;
    final settings = ref.read(readerSettingsProvider);
    if (!settings.epubAutoPageTurn) return;

    _autoPageTurnTimer = Timer.periodic(
      Duration(seconds: settings.autoPageTurnIntervalSeconds),
      (_) {
        if (!mounted ||
            !_isEpubLoaded ||
            _seekInFlight ||
            _displayedSeekInFlight ||
            _hasActiveSelection ||
            _ttsSpeaking ||
            _openingImage ||
            _autoPageTurnInFlight ||
            !(ModalRoute.isCurrentOf(context) ?? true)) {
          return;
        }
        _autoPageTurnInFlight = true;
        _autoPageTurnWatchdog = Timer(
          Duration(seconds: settings.autoPageTurnIntervalSeconds * 2),
          () {
            _autoPageTurnInFlight = false;
            _autoPageTurnWatchdog = null;
          },
        );
        _goForward();
      },
    );
  }

  void _goForward() {
    if (!_isEpubLoaded || _hasActiveSelection) {
      debugPrint(
        '[READER] goForward blocked: loaded=$_isEpubLoaded '
        'selection=$_hasActiveSelection',
      );
      return;
    }
    debugPrint('[READER] goForward executing');
    if (!ref.read(readerSettingsProvider).scrollView) {
      _sessionTracker.recordPageTurn();
    }
    unawaited(_advanceEpubAndHandleNovelEnd());
  }

  Future<void> _advanceEpubAndHandleNovelEnd() async {
    final reachedEnd = await _epubController.next();
    if (!mounted || !reachedEnd) return;
    // The JS bridge also emits this event. The Dart return value is a second
    // path so an end event cannot be lost if the WebView handler is delayed.
    _onEpubReachedEnd();
  }

  /// Called by epub.js only when a forward turn reaches the final spine item.
  /// This is the authoritative end signal for generated one-episode EPUBs;
  /// displayed-page metadata can be absent or incomplete for those files.
  void _onEpubReachedEnd() {
    if (!mounted) return;
    final settings = ref.read(readerSettingsProvider);
    final chapterCount = widget.novelEpisodeCount;
    final chapterIndex = widget.novelEpisodeIndex;
    final nextChapter = widget.onNovelProgressSeek;
    debugPrint(
      '[READER] novel end: autoNext=${settings.autoNextNovelChapter} '
      'episode=${chapterIndex == null ? "?" : chapterIndex + 1}/'
      '${chapterCount ?? "?"} nativeNovel=${nextChapter != null} '
      'inFlight=$_novelChapterSeekInFlight',
    );
    if (!settings.autoNextNovelChapter ||
        !widget.progressFromDisplayedPage ||
        _novelChapterSeekInFlight) {
      return;
    }
    if (chapterIndex == null || chapterIndex < 0 || nextChapter == null) {
      return;
    }
    _novelChapterSeekInFlight = true;
    unawaited(
      nextChapter(context, chapterIndex + 1, 0.0).whenComplete(() {
        if (mounted) _novelChapterSeekInFlight = false;
      }),
    );
  }

  void _goBackward() {
    if (!_isEpubLoaded || _hasActiveSelection) {
      debugPrint(
        '[READER] goBackward blocked: loaded=$_isEpubLoaded '
        'selection=$_hasActiveSelection',
      );
      return;
    }
    debugPrint('[READER] goBackward executing');
    if (!ref.read(readerSettingsProvider).scrollView) {
      _sessionTracker.recordPageTurn();
    }
    _epubController.prev();
  }

  void _onContentPinched(double scale) {
    if (!mounted || !scale.isFinite || scale <= 0) return;
    if (scale >= 1.12) {
      unawaited(_openEpubPageSnapshotZoom(scale));
      return;
    }
    final current = ref.read(readerSettingsProvider).fontSize;
    final next = (current * scale)
        .clamp(kMinReaderFontSize, kMaxReaderFontSize)
        .roundToDouble();
    if ((next - current).abs() < 1) return;
    ref.read(readerSettingsProvider.notifier).setFontSize(next);
  }

  Future<void> _openEpubPageSnapshotZoom(double initialScale) async {
    if (_openingImage || !_isEpubLoaded) return;
    _openingImage = true;
    try {
      // Let the final touch frame reach the WebView before capturing it.
      await Future<void>.delayed(const Duration(milliseconds: 80));
      final bytes = await _epubController.takePageZoomSnapshot();
      if (!mounted || bytes == null || bytes.isEmpty) return;
      await Navigator.of(context).push(
        namedRoute(
          'epub_page_snapshot_zoom',
          (_) => EpubPageSnapshotZoomView(
            bytes: bytes,
            initialScale: initialScale,
          ),
          fullscreenDialog: true,
        ),
      );
    } catch (_) {
      // The EPUB remains usable if the platform cannot capture this WebView.
    } finally {
      _openingImage = false;
    }
  }

  double _novelOverallProgress(double episodeProgress) {
    final count = widget.novelEpisodeCount;
    final index = widget.novelEpisodeIndex;
    if (!widget.progressFromDisplayedPage ||
        count == null ||
        count <= 0 ||
        index == null ||
        index < 0) {
      return episodeProgress.clamp(0.0, 1.0).toDouble();
    }
    return ((index + episodeProgress.clamp(0.0, 1.0)) / count)
        .clamp(0.0, 1.0)
        .toDouble();
  }

  Future<void> _persistDisplayedSeekLocation(double episodeProgress) async {
    if (_pendingRemoteProgress != null || !_isEpubLoaded) return;
    try {
      final location = await _epubController.getCurrentLocation();
      if (!mounted || !_isEpubCfi(location.startCfi)) return;
      _currentCfi = location.startCfi;
      _progressPersistence.queueSave(
        location.startCfi,
        _novelOverallProgress(episodeProgress.clamp(0.0, 1.0)),
        href: location.href,
        hrefProgression: location.hrefProgression,
      );
    } catch (_) {
      // The visual seek is already complete; a failed location refresh must
      // not interrupt reading.
    }
  }

  void _seekToProgress(double value) {
    if (!_isEpubLoaded) return;

    final target = value.clamp(0.0, 1.0).toDouble();
    if (_seekInFlight) {
      _pendingSeek = target;
      _scheduleSeekPreviewCapture(target);
      return;
    }
    _seekInFlight = true;
    if (widget.progressFromDisplayedPage) {
      _displayedSeekInFlight = true;
      _seekSettleFallback = Timer(const Duration(seconds: 90), () {
        _displayedSeekInFlight = false;
        _onSeekSettled();
      });
      _epubController.toDisplayedProgress(target);
    } else {
      _seekSettleFallback = Timer(_kSeekSettleTimeout, _onSeekSettled);
      _epubController.toProgressPercentage(target);
    }
    _scheduleSeekPreviewCapture(target);
  }

  void _scheduleSeekPreviewCapture(double targetProgress) {
    if (!ref.read(readerSettingsProvider).seekPreview || !_isEpubLoaded) {
      return;
    }
    _seekPreviewCaptureTimer?.cancel();
    final generation = ++_seekPreviewGeneration;
    _seekPreviewCaptureTimer = Timer(const Duration(milliseconds: 240), () {
      unawaited(_captureSeekPreview(generation, targetProgress));
    });
  }

  Future<void> _captureSeekPreview(
    int generation,
    double targetProgress,
  ) async {
    if (!mounted || generation != _seekPreviewGeneration || !_isEpubLoaded) {
      return;
    }
    if (_seekInFlight) {
      _seekPreviewCaptureTimer = Timer(const Duration(milliseconds: 120), () {
        unawaited(_captureSeekPreview(generation, targetProgress));
      });
      return;
    }
    try {
      // WebView relocation can precede its image/layout frame. Give it time
      // to paint, and retry once if the platform screenshot returns no bytes.
      await Future<void>.delayed(const Duration(milliseconds: 220));
      if (!mounted || generation != _seekPreviewGeneration) return;
      Uint8List? image;
      final imageRefs = await _epubController.getVisibleImageRefs();
      final pageImage = imageRefs.where((ref) => ref.pageLike).firstOrNull;
      // Fixed-layout manga EPUBs often render a full page in an accelerated
      // WebView layer that takeScreenshot omits. Read that original image
      // from the already-extracted EPUB content directory instead.
      if (pageImage != null) {
        try {
          final contentPath = await _epubImageContentDirectory();
          image = await compute(epubSeekImagePreviewJob, (
            contentPath,
            pageImage.href,
            pageImage.index,
            ref.read(readerSettingsProvider).readingDirection ==
                ReaderDirection.rtl,
            pageImage.imageHref,
          ));
        } catch (_) {
          // Text EPUBs and nonstandard page assets still use the WebView view.
        }
      }
      image ??= await _epubController.takeSeekPreview();
      if (image == null && mounted && generation == _seekPreviewGeneration) {
        await Future<void>.delayed(const Duration(milliseconds: 260));
        if (!mounted || generation != _seekPreviewGeneration) return;
        image = await _epubController.takeSeekPreview();
      }
      if (mounted && generation == _seekPreviewGeneration && image != null) {
        _seekPreviewImage.value = (progress: targetProgress, bytes: image);
      }
    } catch (_) {
      // A preview is a convenience; screenshot failure must not interrupt
      // page seeking or reading.
    }
  }

  /// Called when a seek navigation settles (its relocation arrived, or the
  /// fallback timeout fired for a display that never relocated). Sends the
  /// latest held target, if any.
  void _onSeekSettled() {
    if (!_seekInFlight) return;
    _seekSettleFallback?.cancel();
    _seekInFlight = false;
    final pending = _pendingSeek;
    _pendingSeek = null;
    if (pending != null) _seekToProgress(pending);
  }

  List<_FlattenedChapter> _flattenChapters(
    List<EpubChapter> chapters, {
    int depth = 0,
  }) {
    final flattened = <_FlattenedChapter>[];

    for (final chapter in chapters) {
      final indent = List.filled(depth, '  ').join();
      flattened.add(
        _FlattenedChapter(title: '$indent${chapter.title}', href: chapter.href),
      );
      if (chapter.subitems.isNotEmpty) {
        flattened.addAll(_flattenChapters(chapter.subitems, depth: depth + 1));
      }
    }

    return flattened;
  }

  bool _isEpubCfi(String value) => value.startsWith('epubcfi(');

  // ── Bookmarks ────────────────────────────────────────────────────

  Future<void> _checkBookmarkState() async {
    if (_currentCfi.isEmpty) return;
    final generation = ++_bookmarkCheckGeneration;
    final cfiToCheck = _currentCfi;
    final existing = await _bookmarkAtCfi(cfiToCheck);
    if (mounted && generation == _bookmarkCheckGeneration) {
      setState(() => _isCurrentPageBookmarked = existing != null);
    }
  }

  /// The bookmark at [cfi], the current location. A bookmark saved while
  /// generated furigana still counted in CFIs is stored in a form the
  /// location never equals, so the section's other bookmarks are compared
  /// as the reader writes CFIs now: its icon shows, and tapping it removes
  /// that bookmark instead of adding a second one.
  Future<Bookmark?> _bookmarkAtCfi(String cfi) async {
    final repo = ref.read(bookmarkRepositoryProvider);
    final exact = await repo.getBookmarkAtCfi(widget.book.id, cfi);
    if (exact != null) return exact;
    final section = cfi.split('!').first;
    final others = [
      for (final bookmark in await repo.getBookmarksForBook(widget.book.id))
        if (bookmark.cfi.split('!').first == section) bookmark,
    ];
    if (others.isEmpty) return null;
    try {
      final written = await _epubController.normalizeCfis([
        for (final bookmark in others) bookmark.cfi,
      ]);
      for (var i = 0; i < others.length && i < written.length; i++) {
        if (written[i] == cfi) return others[i];
      }
    } catch (_) {
      // Best effort: the web view can be gone (closing, rebuilding).
    }
    return null;
  }

  Future<void> _toggleBookmark() async {
    if (!_isEpubLoaded || _currentCfi.isEmpty) return;

    final repo = ref.read(bookmarkRepositoryProvider);
    final existing = await _bookmarkAtCfi(_currentCfi);
    if (existing != null) {
      await repo.deleteBookmark(existing.id);
      AppHaptics.light();
      if (mounted) {
        _checkBookmarkState();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(context.l10n.readerBookmarkRemoved),
            duration: const Duration(seconds: 1),
          ),
        );
      }
    } else {
      final cfi = _currentCfi;
      final chapterTitle = await _epubController.chapterTitleAt(cfi);
      await repo.addBookmark(
        bookId: widget.book.id,
        cfi: cfi,
        progress: _progress,
        chapterTitle: chapterTitle,
      );
      AppHaptics.medium();
      if (mounted) {
        _checkBookmarkState();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(context.l10n.readerPageBookmarked),
            duration: const Duration(seconds: 5),
          ),
        );
      }
    }
  }

  void _showSearchSheet() {
    _search.resumeIfInterrupted();
    showBookSearchSheet(
      context,
      session: _search,
      onOpenHit: (hit) {
        if (_isEpubLoaded) _epubController.showSearchHit(hit.cfi, hit.match);
      },
    );
  }

  void _showBookmarksSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (context) => BookmarksSheet(
        bookId: widget.book.id,
        onNavigate: (cfi) {
          if (_isEpubLoaded) {
            _epubController.display(cfi: cfi);
          }
        },
        onBookmarkDeleted: _checkBookmarkState,
      ),
    );
  }

  void _showHighlightsSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (context) => HighlightsSheet(
        bookId: widget.book.id,
        onNavigate: (cfiRange) {
          if (_isEpubLoaded) {
            _epubController.display(cfi: cfiRange);
          }
        },
        onRemoveHighlight: (cfiRange) {
          _epubController.removeHighlight(cfiRange);
        },
      ),
    );
  }

  void _showHighlightDetails(String cfiRange) {
    showModalBottomSheet(
      context: context,
      builder: (context) => HighlightDetailsSheet(
        bookId: widget.book.id,
        cfiRange: cfiRange,
        onRemoveHighlight: _epubController.removeHighlight,
      ),
    );
  }

  // ── Highlights ──────────────────────────────────────────────────

  Future<void> _restoreHighlights() async {
    if (_hasRestoredHighlights) return;

    if (!mounted) return;

    final highlights = await ref
        .read(highlightRepositoryProvider)
        .getAllHighlightsForBook(widget.book.id);
    if (!mounted) return;

    for (final h in highlights) {
      final color = HighlightColor.fromName(h.color);
      _epubController.addHighlight(
        cfi: h.cfiRange,
        color: color.color,
        text: h.selectedText,
      );
    }
    if (highlights.isNotEmpty) {
      debugPrint('[READER] restored ${highlights.length} highlights');
    }
    _hasRestoredHighlights = true;
  }

  /// Returns the new highlight's id, or null when none was made.
  Future<int?> _createHighlight(
    String cfi,
    String text,
    HighlightColor color,
  ) async {
    if (cfi.isEmpty) return null;
    // Persist first; if the DB write fails the visual highlight would be
    // orphaned (visible until reload, gone afterward), so don't apply it.
    final int id;
    try {
      id = await ref
          .read(highlightRepositoryProvider)
          .addHighlight(
            bookId: widget.book.id,
            cfiRange: cfi,
            selectedText: text,
            color: color.name,
          );
    } catch (_) {
      return null;
    }
    if (!mounted) return null;

    _epubController.addHighlight(cfi: cfi, color: color.color, text: text);
    _dismissSelectionBar();
    AppHaptics.medium();
    return id;
  }

  /// Highlights the selection in the first colour, then opens the note
  /// editor for it. Cancelling the editor keeps the plain highlight.
  Future<void> _createHighlightWithNote(String cfi, String text) async {
    final id = await _createHighlight(cfi, text, HighlightColor.values.first);
    if (id == null || !mounted) return;
    await showHighlightNoteEditor(context, highlightId: id);
  }

  void _dismissSelectionBar() {
    _epubController.clearSelection();
    setState(() {
      _selectionData = null;
      _hasActiveSelection = false;
    });
  }

  Widget _buildTopBar({bool atTop = true}) {
    final l10n = context.l10n;

    final bar = ReaderBarScrim(
      atTop: atTop,
      child: SafeArea(
        top: atTop,
        bottom: !atTop,
        child: Row(
          children: [
            IconButton(
              icon: const Icon(Icons.arrow_back, color: Colors.white),
              onPressed: () => Navigator.of(context).pop(),
              tooltip: l10n.commonBack,
            ),
            Expanded(
              child: Text(
                widget.book.title,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.w500,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            IconButton(
              icon: const Icon(Icons.search, color: Colors.white),
              tooltip: l10n.readerSearchTooltip,
              onPressed: _showSearchSheet,
            ),
            if (_chapters.isNotEmpty)
              IconButton(
                icon: const Icon(Icons.list, color: Colors.white),
                tooltip: l10n.readerTableOfContents,
                onPressed: () => _showChapterDrawer(context),
              ),
            if (widget.onShowNativeNovelEpisodes != null)
              IconButton(
                icon: const Icon(
                  Icons.library_books_outlined,
                  color: Colors.white,
                ),
                tooltip: l10n.freeBooksNovelChapter,
                onPressed: () =>
                    widget.onShowNativeNovelEpisodes?.call(context),
              ),
            IconButton(
              icon: Icon(
                _isCurrentPageBookmarked
                    ? Icons.bookmark
                    : Icons.bookmark_border,
                color: _isCurrentPageBookmarked ? Colors.amber : Colors.white,
              ),
              tooltip: _isCurrentPageBookmarked
                  ? l10n.readerRemoveBookmarkTooltip
                  : l10n.readerBookmarkPageTooltip,
              onPressed: _toggleBookmark,
            ),
            IconButton(
              icon: const Icon(Icons.bookmarks_outlined, color: Colors.white),
              tooltip: l10n.readerViewBookmarksTooltip,
              onPressed: _showBookmarksSheet,
            ),
            IconButton(
              icon: Icon(Icons.highlight, color: Colors.white),
              tooltip: l10n.readerHighlightsTooltip,
              onPressed: _showHighlightsSheet,
            ),
            IconButton(
              icon: const Icon(Icons.settings, color: Colors.white),
              tooltip: l10n.settingsTitle,
              onPressed: () {
                AppHaptics.light();
                _showSettingsSheet(context);
              },
            ),
          ],
        ),
      ),
    );
    // Seven buttons at 48 dp need 336 dp: on narrow phones (320 dp) they
    // drop the padding that rounds them up to 48 and take 40 each.
    if (MediaQuery.sizeOf(context).width >= 400) return bar;
    return IconButtonTheme(
      data: IconButtonThemeData(
        style: IconButton.styleFrom(
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
      ),
      child: bar,
    );
  }

  Widget _buildBottomBar(ReaderSettings settings) {
    return ReaderSeekBar(
      value: _progress.clamp(0.0, 1.0),
      isRtl: settings.readingDirection == ReaderDirection.rtl,
      leadingLabel: (value) => '${(value * 100).toInt()}%',
      showPreview: settings.seekPreview,
      onChangeStart: (_) {
        _seekPreviewCaptureTimer?.cancel();
        _seekPreviewGeneration++;
        _seekPreviewImage.value = null;
      },
      previewBuilder: (value) =>
          ValueListenableBuilder<({double progress, Uint8List bytes})?>(
            valueListenable: _seekPreviewImage,
            builder: (context, preview, _) =>
                preview == null || (preview.progress - value).abs() > 0.005
                ? ColoredBox(
                    color: const Color(0xff202020),
                    child: Center(
                      child: Text(
                        '${(value * 100).round()}%',
                        style: const TextStyle(color: Colors.white),
                      ),
                    ),
                  )
                : Image.memory(
                    preview.bytes,
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                    errorBuilder: (_, _, _) => const ColoredBox(
                      color: Color(0xff202020),
                      child: Center(
                        child: Icon(
                          Icons.menu_book_outlined,
                          color: Colors.white54,
                        ),
                      ),
                    ),
                  ),
          ),
      // Live page preview while scrubbing; [_seekToProgress] coalesces the
      // bridge traffic.
      onChanged: _isEpubLoaded ? _seekToProgress : null,
      // The last onChanged already navigated to this position; just commit
      // it so the thumb doesn't snap back while the relocation is en route.
      onChangeEnd: _isEpubLoaded
          ? (value) => setState(() => _progress = value)
          : null,
    );
  }

  Widget _buildLoadingOverlay(BuildContext context, Color backgroundColor) {
    return Container(
      key: const Key('reader-loading-overlay'),
      color: backgroundColor,
      child: Center(
        child: CircularProgressIndicator(
          color:
              ThemeData.estimateBrightnessForColor(backgroundColor) ==
                  Brightness.dark
              ? Colors.white
              : Colors.black,
        ),
      ),
    );
  }

  Widget _buildErrorState(BuildContext context) {
    final l10n = context.l10n;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.error_outline, size: 48),
            const SizedBox(height: 12),
            Text(
              _errorMessage ?? l10n.readerUnknownError,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                FilledButton.icon(
                  onPressed: _loadEpubData,
                  icon: const Icon(Icons.refresh),
                  label: Text(l10n.commonRetry),
                ),
                const SizedBox(width: 12),
                OutlinedButton.icon(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.arrow_back),
                  label: Text(l10n.commonBack),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _showChapterDrawer(BuildContext context) {
    final l10n = context.l10n;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (context) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        maxChildSize: 0.9,
        builder: (context, scrollController) => Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                l10n.readerTableOfContents,
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView.builder(
                controller: scrollController,
                itemCount: _chapters.length,
                itemBuilder: (context, index) {
                  final chapter = _chapters[index];
                  return ListTile(
                    title: Text(chapter.title),
                    onTap: () {
                      Navigator.pop(context);
                      if (!_isEpubLoaded) return;
                      _epubController.display(cfi: chapter.href);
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

  void _showSettingsSheet(BuildContext context) {
    showReaderSettingsSheet(
      context: context,
      builder: (sheetContext) => EpubReaderSettingsSheet(
        bookLanguage: _bookLanguage,
        ttsActive: _ttsActiveNotifier,
        isNativeNovel: widget.onNovelProgressSeek != null,
        onToggleTts: _toggleTts,
        onOpenBubbleMagnifier: () {
          Navigator.of(sheetContext).pop();
          unawaited(_openCurrentEpubBubbleMagnifier());
        },
        onOpenAllSettings: () {
          AppHaptics.light();
          Navigator.of(sheetContext).pop();
          unawaited(_openAllReaderSettings());
        },
      ),
    );
  }

  Future<void> _toggleTts() async {
    if (_ttsSpeaking || _ttsStarting) {
      _ttsGeneration++;
      _ttsLastUtteranceId = null;
      await _ttsChannel.invokeMethod<void>('stop').catchError((_) {});
      if (mounted) {
        setState(() {
          _ttsStarting = false;
          _ttsSpeaking = false;
        });
        _ttsActiveNotifier.value = false;
      }
      return;
    }
    if (!_isEpubLoaded) return;

    final generation = ++_ttsGeneration;
    setState(() => _ttsStarting = true);
    _ttsActiveNotifier.value = true;
    try {
      final text = (await _epubController.getCurrentPageText())
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (!mounted || generation != _ttsGeneration) return;
      if (text.isEmpty) {
        setState(() => _ttsStarting = false);
        _ttsActiveNotifier.value = false;
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(context.l10n.readerTtsNoText)));
        return;
      }

      final chunks = _ttsChunks(text);
      final utterancePrefix = 'reader-$generation';
      _ttsLastUtteranceId = '$utterancePrefix-${chunks.length - 1}';
      setState(() {
        _ttsStarting = false;
        _ttsSpeaking = true;
      });
      _ttsActiveNotifier.value = true;
      for (var i = 0; i < chunks.length; i++) {
        if (!mounted || generation != _ttsGeneration) return;
        await _ttsChannel.invokeMethod<void>('speak', {
          'text': chunks[i],
          'language': _bookLanguage ?? 'ja',
          'queue': i > 0,
          'utteranceId': '$utterancePrefix-$i',
          'notifyCompletion': i == chunks.length - 1,
        });
      }
    } on PlatformException catch (error) {
      if (!mounted || generation != _ttsGeneration) return;
      setState(() {
        _ttsStarting = false;
        _ttsSpeaking = false;
      });
      _ttsActiveNotifier.value = false;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            context.l10n.readerTtsError(details: error.message ?? error.code),
          ),
        ),
      );
    } catch (error) {
      if (!mounted || generation != _ttsGeneration) return;
      setState(() {
        _ttsStarting = false;
        _ttsSpeaking = false;
      });
      _ttsActiveNotifier.value = false;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.readerTtsError(details: '$error'))),
      );
    }
  }

  Future<dynamic> _handleTtsEvent(MethodCall call) async {
    if (call.method == 'completed' && call.arguments == _ttsLastUtteranceId) {
      _ttsLastUtteranceId = null;
      if (mounted) {
        setState(() => _ttsSpeaking = false);
        _ttsActiveNotifier.value = false;
      }
    } else if (call.method == 'error' && mounted) {
      final event = call.arguments;
      if (event is Map && event['utteranceId'] != _ttsLastUtteranceId) {
        return null;
      }
      _ttsLastUtteranceId = null;
      setState(() {
        _ttsStarting = false;
        _ttsSpeaking = false;
      });
      _ttsActiveNotifier.value = false;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            context.l10n.readerTtsError(details: '${call.arguments ?? ''}'),
          ),
        ),
      );
      return null;
    }
    return null;
  }

  List<String> _ttsChunks(String text) {
    const maxRunes = 3000;
    final chunks = <String>[];
    final current = StringBuffer();
    var count = 0;
    for (final rune in text.runes) {
      current.writeCharCode(rune);
      count += rune > 0xFFFF ? 2 : 1;
      if (count >= maxRunes) {
        chunks.add(current.toString().trim());
        current.clear();
        count = 0;
      }
    }
    if (current.isNotEmpty) chunks.add(current.toString().trim());
    return chunks.where((chunk) => chunk.isNotEmpty).toList(growable: false);
  }
}

class _FlattenedChapter {
  final String title;
  final String href;

  const _FlattenedChapter({required this.title, required this.href});
}

// ── Highlight speed-dial FAB ──────────────────────────────────────────

class _HighlightSpeedDial extends StatefulWidget {
  final bool isLocked;
  final void Function(HighlightColor color) onColorSelected;
  final VoidCallback onAddNote;
  final VoidCallback onLockedTap;
  final VoidCallback onExpandToSentence;

  const _HighlightSpeedDial({
    required this.isLocked,
    required this.onColorSelected,
    required this.onAddNote,
    required this.onLockedTap,
    required this.onExpandToSentence,
  });

  @override
  State<_HighlightSpeedDial> createState() => _HighlightSpeedDialState();
}

class _HighlightSpeedDialState extends State<_HighlightSpeedDial>
    with SingleTickerProviderStateMixin {
  late final AnimationController _entryController;
  late final Animation<double> _entryAnimation;
  bool _expanded = false;

  @override
  void initState() {
    super.initState();
    _entryController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 200),
    );
    _entryAnimation = CurvedAnimation(
      parent: _entryController,
      curve: Curves.easeOutBack,
    );
    _entryController.forward();
  }

  @override
  void dispose() {
    _entryController.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _HighlightSpeedDial oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isLocked && _expanded) {
      setState(() {
        _expanded = false;
      });
    }
  }

  void _toggle() => setState(() => _expanded = !_expanded);

  @override
  Widget build(BuildContext context) {
    final colors = HighlightColor.values;
    final theme = Theme.of(context);
    final isLocked = widget.isLocked;
    final l10n = context.l10n;

    return Positioned(
      bottom: 100,
      right: 16,
      child: FadeTransition(
        opacity: _entryAnimation,
        child: ScaleTransition(
          scale: _entryAnimation,
          alignment: Alignment.bottomRight,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Color dots — shown when expanded
              for (var i = 0; i < colors.length; i++)
                AnimatedScale(
                  scale: _expanded && !isLocked ? 1.0 : 0.0,
                  duration: Duration(
                    milliseconds: _expanded && !isLocked ? 150 + i * 40 : 100,
                  ),
                  curve: _expanded && !isLocked
                      ? Curves.easeOutBack
                      : Curves.easeIn,
                  child: FloatingActionButton.small(
                    heroTag: null,
                    tooltip: switch (colors[i]) {
                      HighlightColor.yellow => l10n.highlightColorYellow,
                      // The color theme names, already translated.
                      HighlightColor.blue => l10n.settingsColorThemeBlue,
                      HighlightColor.green => l10n.settingsColorThemeGreen,
                      HighlightColor.pink => l10n.settingsColorThemePink,
                    },
                    backgroundColor: colors[i].color,
                    elevation: 4,
                    shape: const CircleBorder(),
                    onPressed: () => widget.onColorSelected(colors[i]),
                  ),
                ),

              // Highlight with a note — shown when expanded
              AnimatedScale(
                scale: _expanded && !isLocked ? 1.0 : 0.0,
                duration: Duration(
                  milliseconds: _expanded && !isLocked
                      ? 150 + colors.length * 40
                      : 100,
                ),
                curve: _expanded && !isLocked
                    ? Curves.easeOutBack
                    : Curves.easeIn,
                child: FloatingActionButton.small(
                  heroTag: null,
                  tooltip: l10n.readerAddNote,
                  elevation: 2,
                  shape: const CircleBorder(),
                  onPressed: widget.onAddNote,
                  child: const Icon(Icons.edit_note, size: 18),
                ),
              ),

              // Select Sentence button — shown when expanded
              AnimatedScale(
                scale: _expanded && !isLocked ? 1.0 : 0.0,
                duration: Duration(
                  milliseconds: _expanded && !isLocked
                      ? 150 + (colors.length + 1) * 40
                      : 100,
                ),
                curve: _expanded && !isLocked
                    ? Curves.easeOutBack
                    : Curves.easeIn,
                child: FloatingActionButton.small(
                  heroTag: null,
                  tooltip: l10n.readerSelectSentence,
                  elevation: 2,
                  shape: const CircleBorder(),
                  onPressed: widget.onExpandToSentence,
                  child: const Icon(Icons.select_all, size: 18),
                ),
              ),
              // Main FAB
              FloatingActionButton.small(
                heroTag: 'highlight_fab',
                onPressed: isLocked ? widget.onLockedTap : _toggle,
                tooltip: isLocked
                    ? l10n.proUnlock
                    : l10n.readerHighlightSelectionTooltip,
                backgroundColor: isLocked
                    ? theme.colorScheme.surfaceContainerHighest
                    : null,
                foregroundColor: isLocked
                    ? theme.colorScheme.onSurfaceVariant
                    : null,
                child: const Icon(Icons.highlight),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
