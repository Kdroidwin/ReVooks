import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../data/models/epub_models.dart';
import '../../data/models/reader_settings.dart';
import '../../data/services/epub_locations_cache.dart';
import '../../data/services/furigana_generator.dart';
import '../reader_interaction_logic.dart';
import 'bridge_transfer.dart';
import 'custom_epub_controller.dart';

/// Builds the set of gesture recognizers that allow the iOS UiKitView
/// (and Android AndroidView) to receive all touch event types.
///
/// On iOS, `EagerGestureRecognizer` conflicts with the platform view's
/// `FlutterTouchInterceptingView` forwarding mechanism, causing touch events
/// to never reach WKWebView content. Instead, we register one recognizer per
/// gesture type so the platform view can claim taps, drags, and long-presses
/// through the normal gesture arena.
///
/// The 30 ms long-press duration ensures that near-instant touches (which are
/// common in epub reading) still get forwarded to the native web view.
Set<Factory<OneSequenceGestureRecognizer>> buildEpubGestureRecognizers() {
  return {
    Factory<VerticalDragGestureRecognizer>(
      () => VerticalDragGestureRecognizer(),
    ),
    Factory<HorizontalDragGestureRecognizer>(
      () => HorizontalDragGestureRecognizer(),
    ),
    Factory<LongPressGestureRecognizer>(
      () => LongPressGestureRecognizer(
        duration: const Duration(milliseconds: 30),
      ),
    ),
    Factory<TapGestureRecognizer>(() => TapGestureRecognizer()),
  };
}

/// Selection data reported by the JS bridge.
class EpubSelectionData {
  final String cfi;
  final String text;
  final Rect? rect;

  const EpubSelectionData({required this.cfi, required this.text, this.rect});
}

/// An image in the book: its section href, DOM position, and original asset
/// reference. The asset reference avoids mismatches when epub.js rewrites the
/// live DOM before sending the image action to Dart.
typedef EpubImageRef = ({
  String href,
  int index,
  String? imageHref,
  bool pageLike,
});

/// Custom EPUB viewer backed by InAppWebView + epub.js.
///
/// All page navigation is driven exclusively by Dart (via
/// [CustomEpubController.next] / [CustomEpubController.prev]).
/// The JS layer does NOT perform swipe-based page turns, which avoids
/// the double-navigation and RTL bugs present in flutter_epub_viewer.
class CustomEpubViewer extends StatefulWidget {
  const CustomEpubViewer({
    super.key,
    required this.controller,
    required this.epubPath,
    this.initialCfi,
    this.direction = 'ltr',
    this.fontSize = 16,
    this.foregroundColor,
    this.backgroundColor,
    this.customCss,
    this.horizontalMargin = 28,
    this.verticalMargin = 28,
    this.lineSpacing = 1,
    this.pageFormatEnabled = false,
    this.pageFormatCharactersPerLine = 40,
    this.pageFormatLinesPerPage = 18,
    this.pageFormatIndentCharacters = 1,
    this.imageContrast = 1,
    this.imageGamma = 1,
    this.forceHorizontalAxis = false,
    this.verticalTextBlocks = 1,
    this.scrollView = false,
    this.expandEpubImages = true,
    this.twoPageSpread = false,
    this.stableSpineProgress = false,
    this.allowEpubScripts = false,
    required this.furiganaMode,
    this.furiganaJlptLevel = 3,
    this.furiganaKnownKanji = const {},
    this.onLoaded,
    this.onReachedEnd,
    this.onChaptersLoaded,
    this.onRelocated,
    this.onSelection,
    this.onSelectionCleared,
    this.onLocationsReady,
    this.onDisplayedProgressSeekSettled,
    this.onFuriganaApplied,
    this.onTouchDown,
    this.onTouchUp,
    this.onWordTapped,
    this.onHighlightPressed,
    this.onSentenceSelected,
    this.onImageLongPressed,
    this.onImagePinched,
    this.onContentPinched,
    this.onTouchCancelled,
    this.onLoadError,
    this.onRendererGone,
    this.onPageCharacters,
    this.onPageKey,
    this.onSearchProgress,
    this.userFont,
    this.onUserFontFailed,
  });

  /// A font the user added, sent before the book, and the CSS family the
  /// theme names it by. Null for the built-in fonts.
  final UserFontSend? userFont;

  /// The WebView could not read the added font registered as [family].
  final void Function(String? family)? onUserFontFailed;

  final CustomEpubController controller;
  final String epubPath;
  final String? initialCfi;
  final String direction;
  final int fontSize;
  final Color? foregroundColor;
  final Color? backgroundColor;
  final Map<String, dynamic>? customCss;
  final int horizontalMargin;
  final int verticalMargin;
  final double lineSpacing;
  final bool pageFormatEnabled;
  final int pageFormatCharactersPerLine;
  final int pageFormatLinesPerPage;
  final int pageFormatIndentCharacters;
  final double imageContrast;
  final double imageGamma;
  final bool forceHorizontalAxis;

  /// Number of stacked text blocks per page for vertical writing modes
  /// (1 = full-height lines, 2 = top/bottom split). Ignored for
  /// horizontal pagination.
  final int verticalTextBlocks;

  /// Scroll view: each chapter is one strip the reader slides through
  /// (epub.js `scrolled` flow) instead of pages. Only read at load, so
  /// changing it needs a new viewer.
  final bool scrollView;

  /// Whether small single-image EPUB sections fill the available page.
  final bool expandEpubImages;
  final bool twoPageSpread;

  /// Web novels use chapter/page progression rather than epub.js's sparse
  /// text-location map, which can make their progress jump backwards.
  final bool stableSpineProgress;
  final bool allowEpubScripts;

  /// Initial furigana mode. Passed to the JS viewer so the first rendered
  /// section applies the mode immediately.
  final FuriganaMode furiganaMode;

  /// JLPT threshold used while [furiganaMode] is [FuriganaMode.aboveLevel].
  /// Read at generateFurigana time, so rebuilds keep it current.
  final int furiganaJlptLevel;

  /// Known kanji (runes) used while [furiganaMode] is
  /// [FuriganaMode.wanikani]. Read per bridge call like [furiganaJlptLevel].
  final Set<int> furiganaKnownKanji;

  final VoidCallback? onLoaded;

  /// The EPUB bridge was asked to advance past its final spine section.
  final VoidCallback? onReachedEnd;
  final ValueChanged<List<EpubChapter>>? onChaptersLoaded;
  final ValueChanged<EpubLocation>? onRelocated;
  final ValueChanged<EpubSelectionData>? onSelection;
  final VoidCallback? onSelectionCleared;
  final VoidCallback? onLocationsReady;
  final ValueChanged<double?>? onDisplayedProgressSeekSettled;

  /// A displayed section's generated furigana has been added.
  final VoidCallback? onFuriganaApplied;

  /// [edges] is where the scroll-view strip stood at touch-down; null in
  /// paginated mode.
  final void Function(double x, double y, ScrollEdges? edges)? onTouchDown;

  /// [inTopOrBottomMargin]: the finger lifted in the page margin above or
  /// below the text.
  /// [scrolledStrip]: the touch scrolled the scroll-view strip, so it is a
  /// drag even when too short to count as a swipe.
  /// [image]: the finger lifted on this image (see [onImageLongPressed]).
  final void Function(
    double x,
    double y,
    bool inTopOrBottomMargin,
    bool scrolledStrip,
    EpubImageRef? image,
  )?
  onTouchUp;
  final void Function(
    String surroundingText,
    int charOffset,
    int blockCharOffset,
    String tappedChar,
    double x,
    double y,
  )?
  onWordTapped;

  /// A long press on a drawn highlight, named by the CFI it was added with, at
  /// ([x], [y]) as for [onTouchUp]. No touch-up follows it.
  final void Function(String cfiRange, double x, double y)? onHighlightPressed;
  final ValueChanged<EpubSelectionData>? onSentenceSelected;

  /// A long press on an image.
  final ValueChanged<EpubImageRef>? onImageLongPressed;

  /// A pinch on an image, with the gesture's zoom factor (1..5).
  final void Function(EpubImageRef image, double scale)? onImagePinched;

  /// A pinch on text, as a multiplier for the EPUB font size.
  final ValueChanged<double>? onContentPinched;

  /// A multi-touch gesture took over the current tap/page-turn gesture.
  final VoidCallback? onTouchCancelled;
  final void Function(String description)? onLoadError;

  /// The web view's renderer died: Android killed it for memory (or it
  /// crashed), or iOS ended its web content process. The page went with it
  /// and this viewer is dead; only a new viewer shows the book again.
  final VoidCallback? onRendererGone;

  /// Visible characters on a newly displayed page, or text revealed in
  /// scroll mode, for the on-device reading statistics.
  final void Function(int count, String? pageKey, double screens)?
  onPageCharacters;

  /// A page-turn key the page itself received; [key] is its DOM name, e.g.
  /// `ArrowLeft` (see `forwardPageTurnKey` in reader_bridge.js).
  final void Function(String key, bool shift)? onPageKey;

  /// A `searchProgress` message from the bridge's `searchBook` (see
  /// `BookSearchSession.onProgress`).
  final ValueChanged<Map<dynamic, dynamic>>? onSearchProgress;

  /// Test-only: viewers ignore the page's `readyToLoad` call, standing in for
  /// it being lost (seen after an Activity pause/resume).
  @visibleForTesting
  static bool debugDropReadyToLoad = false;

  @override
  State<CustomEpubViewer> createState() => _CustomEpubViewerState();
}

class _CustomEpubViewerState extends State<CustomEpubViewer> {
  InAppWebViewController? _webViewController;
  bool _loadBookInvoked = false;

  late final _settings = InAppWebViewSettings(
    isInspectable: kDebugMode,
    javaScriptEnabled: true,
    javaScriptCanOpenWindowsAutomatically: false,
    allowFileAccess: false,
    allowFileAccessFromFileURLs: false,
    allowUniversalAccessFromFileURLs: false,
    // EPUB resources are already loaded from the archive. Prevent an
    // untrusted book from making background requests to the network.
    blockNetworkLoads: true,
    mediaPlaybackRequiresUserGesture: false,
    transparentBackground: true,
    supportZoom: false,
    allowsInlineMediaPlayback: true,
    disableLongPressContextMenuOnLinks: false,
    iframeAllowFullscreen: true,
    allowsLinkPreview: false,
    verticalScrollBarEnabled: false,
    horizontalScrollBarEnabled: false,
    // On Android this pins every move/up event to the touch-down Y: the
    // bridge would see each vertical swipe as a tap on its start point (no
    // swipe down for the controls), and horizontal text could not scroll in
    // scroll view. Paginated pages can't scroll anyway (overflow: hidden).
    // iOS only stops the vertical bounce, so it keeps the flag when paginated.
    disableVerticalScroll:
        defaultTargetPlatform == TargetPlatform.iOS && !widget.scrollView,
    // Without it, Android takes the whole app down when the renderer dies
    // (killed for memory, or crashed); see onRenderProcessGone below.
    useOnRenderProcessGone: true,
  );

  @override
  Widget build(BuildContext context) {
    return InAppWebView(
      initialFile: 'assets/epub_viewer/reader.html',
      initialSettings: _settings,
      preventGestureDelay: true,
      gestureRecognizers: buildEpubGestureRecognizers(),
      onWebViewCreated: (controller) {
        _webViewController = controller;
        widget.controller.attach(controller);
        _registerHandlers(controller);
      },
      // Trigger loadBook from onLoadStop (fires after WebViewClient.onPageFinished)
      // rather than relying solely on the JS-initiated readyToLoad callHandler,
      // which can race with handler registration after Activity pause/resume and
      // leave the reader stuck on a forever-spinning load.
      onLoadStop: (controller, url) {
        if (!_isActiveController(controller)) return;
        unawaited(_loadBook());
      },
      onConsoleMessage: (controller, msg) {
        if (kDebugMode) debugPrint('EPUB_JS: ${msg.message}');
      },
      onPermissionRequest: (controller, request) async {
        return PermissionResponse(
          resources: request.resources,
          action: PermissionResponseAction.DENY,
        );
      },
      onReceivedError: (controller, request, error) {
        debugPrint(
          'EPUB_WEBVIEW error: ${error.type} ${error.description} '
          'url=${request.url}',
        );
        widget.onLoadError?.call(error.description);
      },
      onReceivedHttpError: (controller, request, response) {
        if (response.statusCode != null && response.statusCode! >= 400) {
          debugPrint(
            'EPUB_WEBVIEW HTTP error: ${response.statusCode} '
            'url=${request.url}',
          );
          widget.onLoadError?.call('HTTP ${response.statusCode}');
        }
      },
      shouldOverrideUrlLoading: (controller, action) async {
        final uri = Uri.tryParse(action.request.url?.toString() ?? '');
        if (uri == null) return NavigationActionPolicy.CANCEL;

        // Chapter documents are rendered from blob URLs. Keep those and the
        // bundled reader page inside the WebView; send ordinary web links to
        // the system browser so book content cannot replace the privileged
        // reader document or reach its JavaScript bridge.
        if (uri.scheme == 'blob' || uri.toString() == 'about:blank') {
          return NavigationActionPolicy.ALLOW;
        }
        if (uri.scheme == 'file' &&
            uri.host.isEmpty &&
            uri.path.endsWith('/assets/epub_viewer/reader.html')) {
          return NavigationActionPolicy.ALLOW;
        }
        if (uri.scheme == 'https' ||
            uri.scheme == 'http' ||
            uri.scheme == 'mailto') {
          try {
            await launchUrl(uri, mode: LaunchMode.externalApplication);
          } catch (_) {
            // A missing browser/mail app should not disrupt reading.
          }
        }
        return NavigationActionPolicy.CANCEL;
      },
      onRenderProcessGone: (_, _) => _onRendererGone(),
      onWebContentProcessDidTerminate: (_) => _onRendererGone(),
    );
  }

  // Not the callback's controller: the plugin hands these callbacks a
  // different wrapper object than onWebViewCreated, so it never matches
  // the one attached.
  void _onRendererGone() {
    final controller = _webViewController;
    if (!mounted || controller == null) return;
    _webViewController = null;
    widget.controller.detach(controller);
    widget.onRendererGone?.call();
  }

  @override
  void dispose() {
    final controller = _webViewController;
    _webViewController = null;
    widget.controller.detach(controller);
    super.dispose();
  }

  /// An image as the bridge names it (`{href, index, imageHref}`), or null
  /// when [message] names none.
  static EpubImageRef? _imageRef(Object? message) {
    if (message is! Map) return null;
    final href = message['href'];
    final index = message['index'];
    final imageHref = message['imageHref'];
    return href is String && href.isNotEmpty && index is num && index >= 0
        ? (
            href: href,
            index: index.toInt(),
            imageHref: imageHref is String ? imageHref : null,
            pageLike: message['pageLike'] == true,
          )
        : null;
  }

  void _registerHandlers(InAppWebViewController controller) {
    controller.addJavaScriptHandler(
      handlerName: 'readyToLoad',
      callback: (_) {
        if (CustomEpubViewer.debugDropReadyToLoad) return null;
        if (!_isActiveController(controller)) return null;
        unawaited(_loadBook());
        return null;
      },
    );

    controller.addJavaScriptHandler(
      handlerName: 'loaded',
      callback: (_) => widget.onLoaded?.call(),
    );

    controller.addJavaScriptHandler(
      handlerName: 'reachedEnd',
      callback: (_) {
        if (!_isActiveController(controller)) return null;
        widget.onReachedEnd?.call();
        return null;
      },
    );

    controller.addJavaScriptHandler(
      handlerName: 'userFontFailed',
      callback: (args) => widget.onUserFontFailed?.call(
        args.isNotEmpty && args[0] is String ? args[0] as String : null,
      ),
    );

    controller.addJavaScriptHandler(
      handlerName: 'chapters',
      callback: (data) {
        debugPrint('[EPUB_DART] chapters handler received ${data.length} args');
        if (data.isNotEmpty && data[0] is List) {
          final chapters = parseChapterList(data[0]);
          debugPrint(
            '[EPUB_DART] parsed ${chapters.length} chapters from direct data',
          );
          widget.onChaptersLoaded?.call(chapters);
        } else {
          // Fallback: try evaluateJavascript if direct data was empty.
          debugPrint(
            '[EPUB_DART] chapters data empty, trying evaluateJavascript fallback',
          );
          if (!_isActiveController(controller)) {
            widget.onChaptersLoaded?.call([]);
            return;
          }
          widget.controller
              .getChapters()
              .then((chapters) {
                if (!_isActiveController(controller)) return;
                debugPrint(
                  '[EPUB_DART] fallback got ${chapters.length} chapters',
                );
                widget.onChaptersLoaded?.call(chapters);
              })
              .catchError((e) {
                if (!_isActiveController(controller)) return;
                debugPrint('[EPUB_DART] chapters fallback error: $e');
                widget.onChaptersLoaded?.call([]);
              });
        }
      },
    );

    controller.addJavaScriptHandler(
      handlerName: 'relocated',
      callback: (data) {
        if (data.isEmpty) return;
        final map = Map<String, dynamic>.from(data[0] as Map);
        widget.onRelocated?.call(EpubLocation.fromJson(map));
      },
    );

    controller.addJavaScriptHandler(
      handlerName: 'pageChars',
      callback: (data) {
        if (data.isEmpty) return;
        final map = Map<String, dynamic>.from(data[0] as Map);
        widget.onPageCharacters?.call(
          (map['count'] as num?)?.toInt() ?? 0,
          map['pageKey'] as String?,
          (map['screens'] as num?)?.toDouble() ?? 0,
        );
      },
    );

    controller.addJavaScriptHandler(
      handlerName: 'locationsReady',
      callback: (data) {
        // Freshly generated locations come along, saved for the next open.
        if (data.isNotEmpty && data[0] is String) {
          unawaited(
            EpubLocationsCache.write(widget.epubPath, data[0] as String),
          );
        }
        widget.onLocationsReady?.call();
        // The initial relocated event can arrive before locations finish
        // generating. Re-report after Dart marks them ready so its progress
        // bar receives the real text or image-spine fallback position.
        if (_isActiveController(controller)) {
          unawaited(
            controller.evaluateJavascript(
              source: 'if (rendition) rendition.reportLocation();',
            ),
          );
        }
      },
    );

    controller.addJavaScriptHandler(
      handlerName: 'displayedProgressSeekSettled',
      callback: (data) {
        final progress = data.isNotEmpty && data.first is num
            ? (data.first as num).toDouble()
            : null;
        widget.onDisplayedProgressSeekSettled?.call(progress);
      },
    );

    controller.addJavaScriptHandler(
      handlerName: 'imagePinched',
      callback: (data) {
        if (data.isEmpty || data[0] is! Map) return;
        final map = Map<String, dynamic>.from(data[0] as Map);
        final image = _imageRef(map);
        final scale = (map['scale'] as num?)?.toDouble();
        if (image != null && scale != null && scale.isFinite) {
          widget.onImagePinched?.call(image, scale.clamp(1.0, 5.0).toDouble());
        }
      },
    );

    controller.addJavaScriptHandler(
      handlerName: 'contentPinched',
      callback: (data) {
        if (data.isEmpty || data[0] is! num) return;
        final scale = (data[0] as num).toDouble();
        if (scale.isFinite && scale > 0) {
          widget.onContentPinched?.call(scale.clamp(0.5, 5.0).toDouble());
        }
      },
    );

    controller.addJavaScriptHandler(
      handlerName: 'touchCancelled',
      callback: (_) => widget.onTouchCancelled?.call(),
    );

    controller.addJavaScriptHandler(
      handlerName: 'furiganaApplied',
      callback: (_) => widget.onFuriganaApplied?.call(),
    );

    controller.addJavaScriptHandler(
      handlerName: 'selection',
      callback: (data) {
        if (data.isEmpty) return;
        final map = Map<String, dynamic>.from(data[0] as Map);
        Rect? rect;
        if (map['rect'] != null) {
          final r = Map<String, dynamic>.from(map['rect'] as Map);
          final renderBox = context.findRenderObject() as RenderBox?;
          if (renderBox != null) {
            final size = renderBox.size;
            rect = Rect.fromLTWH(
              (r['left'] as num).toDouble() * size.width,
              (r['top'] as num).toDouble() * size.height,
              (r['width'] as num).toDouble() * size.width,
              (r['height'] as num).toDouble() * size.height,
            );
          }
        }
        widget.onSelection?.call(
          EpubSelectionData(
            cfi: map['cfi'] as String? ?? '',
            text: map['text'] as String? ?? '',
            rect: rect,
          ),
        );
      },
    );

    controller.addJavaScriptHandler(
      handlerName: 'selectionCleared',
      callback: (_) => widget.onSelectionCleared?.call(),
    );

    controller.addJavaScriptHandler(
      handlerName: 'hapticFeedback',
      callback: (_) => HapticFeedback.heavyImpact(),
    );

    controller.addJavaScriptHandler(
      handlerName: 'currentLocation',
      callback: (data) {
        if (data.isEmpty) return;
        final map = Map<String, dynamic>.from(data[0] as Map);
        widget.controller.completeCurrentLocation(map);
      },
    );

    controller.addJavaScriptHandler(
      handlerName: 'searchProgress',
      callback: (data) {
        if (data.isNotEmpty && data[0] is Map) {
          widget.onSearchProgress?.call(data[0] as Map);
        }
      },
    );

    controller.addJavaScriptHandler(
      handlerName: 'pageText',
      callback: (data) {
        if (data.isEmpty) return;
        final map = Map<String, dynamic>.from(data[0] as Map);
        widget.controller.completePageText(map['text'] as String? ?? '');
      },
    );

    controller.addJavaScriptHandler(
      handlerName: 'touchDown',
      callback: (data) {
        if (data.length >= 2) {
          final x = (data[0] as num).toDouble();
          final y = (data[1] as num).toDouble();
          debugPrint(
            '[EPUB_DART] touchDown x=${x.toStringAsFixed(3)} '
            'y=${y.toStringAsFixed(3)}',
          );
          widget.onTouchDown?.call(
            x,
            y,
            ScrollEdges.fromBridge(data.length >= 3 ? data[2] : null),
          );
        }
      },
    );

    controller.addJavaScriptHandler(
      handlerName: 'touchUp',
      callback: (data) {
        if (data.length >= 2) {
          final x = (data[0] as num).toDouble();
          final y = (data[1] as num).toDouble();
          final inTopOrBottomMargin = data.length >= 3 && data[2] == true;
          final scrolledStrip = data.length >= 4 && data[3] == true;
          final image = _imageRef(data.length >= 5 ? data[4] : null);
          debugPrint(
            '[EPUB_DART] touchUp x=${x.toStringAsFixed(3)} '
            'y=${y.toStringAsFixed(3)} margin=$inTopOrBottomMargin '
            'scrolled=$scrolledStrip image=${image?.index}',
          );
          widget.onTouchUp?.call(
            x,
            y,
            inTopOrBottomMargin,
            scrolledStrip,
            image,
          );
        }
      },
    );

    controller.addJavaScriptHandler(
      handlerName: 'imageLongPressed',
      callback: (data) {
        final image = _imageRef(data.isEmpty ? null : data[0]);
        if (image != null) widget.onImageLongPressed?.call(image);
      },
    );

    controller.addJavaScriptHandler(
      handlerName: 'wordTapped',
      callback: (data) {
        if (data.isEmpty) return;
        final map = Map<String, dynamic>.from(data[0] as Map);
        final surroundingText = map['surroundingText'] as String? ?? '';
        final charOffset = (map['charOffset'] as num?)?.toInt() ?? 0;
        final blockCharOffset =
            (map['blockCharOffset'] as num?)?.toInt() ?? charOffset;
        final tappedChar = map['tappedChar'] as String? ?? '';
        final x = (map['x'] as num?)?.toDouble() ?? 0;
        final y = (map['y'] as num?)?.toDouble() ?? 0;
        debugPrint(
          '[EPUB_DART] wordTapped '
          'offset=$charOffset blockOffset=$blockCharOffset '
          'textLen=${surroundingText.length}',
        );
        widget.onWordTapped?.call(
          surroundingText,
          charOffset,
          blockCharOffset,
          tappedChar,
          x,
          y,
        );
      },
    );

    controller.addJavaScriptHandler(
      handlerName: 'highlightPressed',
      callback: (data) {
        if (data.length < 3) return;
        widget.onHighlightPressed?.call(
          data[0] as String,
          (data[1] as num).toDouble(),
          (data[2] as num).toDouble(),
        );
      },
    );

    controller.addJavaScriptHandler(
      handlerName: 'sentenceSelected',
      callback: (data) {
        if (data.isEmpty) return;
        final map = Map<String, dynamic>.from(data[0] as Map);
        Rect? rect;
        if (map['rect'] != null) {
          final r = Map<String, dynamic>.from(map['rect'] as Map);
          final renderBox = context.findRenderObject() as RenderBox?;
          if (renderBox != null) {
            final size = renderBox.size;
            rect = Rect.fromLTWH(
              (r['left'] as num).toDouble() * size.width,
              (r['top'] as num).toDouble() * size.height,
              (r['width'] as num).toDouble() * size.width,
              (r['height'] as num).toDouble() * size.height,
            );
          }
        }
        debugPrint(
          '[EPUB_DART] sentenceSelected '
          'textLen=${(map['text'] as String? ?? '').length}',
        );
        widget.onSentenceSelected?.call(
          EpubSelectionData(
            cfi: map['cfi'] as String? ?? '',
            text: map['text'] as String? ?? '',
            rect: rect,
          ),
        );
      },
    );

    controller.addJavaScriptHandler(
      handlerName: 'generateFurigana',
      callback: (data) {
        // Accept either ['a','b'] or [['a','b']] depending on how the JS
        // bridge serializes the batch.
        final raw = data.isNotEmpty && data[0] is List ? data[0] as List : data;
        final inputs = raw.map((e) => e?.toString() ?? '').toList();
        // The webview plugin awaits this future before resolving the JS
        // promise, so the reply blocks until MeCab is ready (or null).
        // Built per call: mode, JLPT level and known kanji can change
        // mid-session.
        return furiganaGeneratorFor(
          widget.furiganaMode,
          widget.furiganaJlptLevel,
          knownKanji: widget.furiganaKnownKanji,
        ).generate(inputs);
      },
    );

    controller.addJavaScriptHandler(
      handlerName: 'needsFurigana',
      callback: (data) {
        final raw = data.isNotEmpty && data[0] is List ? data[0] as List : data;
        // Pure character-level check — no MeCab, so it answers immediately.
        // Built per call so the mode's current threshold applies; an
        // unfiltered mode (null) keeps every authored ruby visible.
        final needsFurigana = furiganaWordFilter(
          widget.furiganaMode,
          widget.furiganaJlptLevel,
          knownKanji: widget.furiganaKnownKanji,
        );
        return [
          for (final e in raw) needsFurigana?.call(e?.toString() ?? '') ?? true,
        ];
      },
    );

    controller.addJavaScriptHandler(
      handlerName: 'pageKey',
      callback: (data) {
        if (data.isEmpty) return;
        widget.onPageKey?.call(
          '${data[0]}',
          data.length > 1 && data[1] == true,
        );
      },
    );

    controller.addJavaScriptHandler(
      handlerName: 'displayError',
      callback: (data) {
        final description = data.isNotEmpty ? '${data[0]}' : 'display error';
        if (kDebugMode) debugPrint('EPUB display error: $description');
        widget.onLoadError?.call(description);
      },
    );
  }

  // Compares platform controllers: the plugin hands onLoadStop a different
  // wrapper than onWebViewCreated, around the same platform controller.
  bool _isActiveController(InAppWebViewController controller) {
    return mounted &&
        identical(_webViewController?.platform, controller.platform);
  }

  Future<bool> _runJavascript(String source) async {
    final controller = _webViewController;
    if (controller == null) return false;

    try {
      await controller.evaluateJavascript(source: source);
      return true;
    } on MissingPluginException catch (error) {
      debugPrint('[EPUB_DART] skipping JS on disposed web view: $error');
      if (identical(_webViewController, controller)) {
        _webViewController = null;
      }
      widget.controller.detach(controller);
      return false;
    }
  }

  Future<void> _loadBook() async {
    if (_loadBookInvoked) return;
    _loadBookInvoked = true;

    final cfiParam = widget.initialCfi != null
        ? '"${widget.initialCfi!.replaceAll('"', '\\\\"')}"'
        : '""';
    final fgHex = widget.foregroundColor != null
        ? () {
            final fg = widget.foregroundColor!;
            final r = (fg.r * 255.0).round().clamp(0, 255);
            final g = (fg.g * 255.0).round().clamp(0, 255);
            final b = (fg.b * 255.0).round().clamp(0, 255);
            return '"#${r.toRadixString(16).padLeft(2, '0')}'
                '${g.toRadixString(16).padLeft(2, '0')}'
                '${b.toRadixString(16).padLeft(2, '0')}"';
          }()
        : '""';

    // jsonEncode produces valid JS object-literal syntax and handles escaping
    // of quotes/backslashes/newlines in values — matches CustomEpubController.
    final cssParam = widget.customCss != null
        ? jsonEncode(widget.customCss)
        : 'null';

    final furiganaParam = jsonEncode(widget.furiganaMode.storageValue);

    // Ship the book to the WebView in bounded base64 chunks streamed from
    // disk — an unbounded transfer OOMs on large EPUBs (MEKURU-1B). Bail out
    // if the WebView goes away mid-transfer (e.g. the user backs out of a
    // large book).
    try {
      final sent = await sendFileToBridge(
        File(widget.epubPath),
        begin: (length) => 'beginEpubTransfer($length)',
        append: 'appendEpubChunk',
        run: _runJavascript,
      );
      if (!sent) return;
    } on IOException catch (error) {
      widget.onLoadError?.call('$error');
      return;
    }

    // The added font goes before loadBook(), so the first chapter already
    // has it. A font that cannot be read must not stop the book.
    final font = widget.userFont;
    if (font != null) {
      try {
        if (!await sendUserFont(font.file, font.family, _runJavascript)) return;
      } on IOException catch (error) {
        debugPrint('[EPUB_DART] added font not sent: $error');
        widget.onUserFontFailed?.call(font.family);
      }
    }

    // Locations an earlier open saved spare epub.js generating them again.
    final cachedLocations = await EpubLocationsCache.read(widget.epubPath);

    await _runJavascript('setExpandEpubImages(${widget.expandEpubImages})');
    await _runJavascript('setReaderLineSpacing(${widget.lineSpacing})');
    await _runJavascript(
      'setReaderPageFormat(${jsonEncode({'enabled': widget.pageFormatEnabled, 'charactersPerLine': widget.pageFormatCharactersPerLine, 'linesPerPage': widget.pageFormatLinesPerPage, 'indentCharacters': widget.pageFormatIndentCharacters})})',
    );
    await _runJavascript(
      'setReaderImageAdjustments('
      '${widget.imageContrast}, ${widget.imageGamma})',
    );

    // Paint the WebView's outer document before epub.js creates the first
    // iframe. This avoids a white flash on dark and AMOLED themes.
    if (widget.backgroundColor != null) {
      final bg = widget.backgroundColor!;
      final r = (bg.r * 255.0).round().clamp(0, 255);
      final g = (bg.g * 255.0).round().clamp(0, 255);
      final b = (bg.b * 255.0).round().clamp(0, 255);
      final bgHex =
          '#${r.toRadixString(16).padLeft(2, '0')}'
          '${g.toRadixString(16).padLeft(2, '0')}'
          '${b.toRadixString(16).padLeft(2, '0')}';
      await _runJavascript('setBodyBackground("$bgHex")');
    }

    await _runJavascript(
      'loadBook('
      '$cfiParam, '
      '"${widget.direction}", '
      '"${widget.scrollView ? 'scrolled' : 'paginated'}", '
      'false, '
      '"${widget.fontSize}", '
      '$fgHex, '
      '$cssParam, '
      '${widget.horizontalMargin}, '
      '${widget.verticalMargin}, '
      '${widget.forceHorizontalAxis}, '
      '$furiganaParam, '
      '${widget.verticalTextBlocks}, '
      '${widget.allowEpubScripts}, '
      '${cachedLocations ?? 'null'}, '
      '${widget.twoPageSpread && !widget.scrollView}, '
      '${widget.stableSpineProgress}'
      ')',
    );
  }
}
