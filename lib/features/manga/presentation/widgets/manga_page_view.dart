import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mekuru/core/platform/image_convert.dart';
import 'package:mekuru/features/manga/data/models/mokuro_models.dart';
import 'package:mekuru/features/manga/data/services/cbz_parser.dart';
import 'package:mekuru/features/manga/presentation/utils/crop_display_geometry.dart';
import 'package:mekuru/features/manga/presentation/widgets/manga_word_highlight_overlay.dart';
import 'package:mekuru/features/manga/presentation/widgets/manga_word_overlay.dart';
import 'package:mekuru/features/manga/presentation/widgets/manga_zoom_viewer.dart';
import 'package:mekuru/features/manga/presentation/widgets/linked_pdf_page_image.dart';
import 'package:mekuru/features/manga/presentation/widgets/colorized_image.dart';
import 'package:mekuru/features/reader/presentation/providers/reader_providers.dart';
import 'package:mekuru/shared/widgets/android_saf_image.dart';
import 'package:path/path.dart' as p;

/// Renders a single manga page image with pinch-to-zoom and word tap targets.
///
/// Uses [MangaZoomViewer] for zoom/pan and, given [pageController], swipe
/// page turns. A [LayoutBuilder] computes the `BoxFit.contain` scale and
/// offset so the [MangaWordOverlay] positions match the rendered image
/// exactly.
///
/// Reports zoom state changes via [onZoomChanged] so the reader can turn
/// off tap navigation while the user is zoomed in.
class MangaPageView extends ConsumerStatefulWidget {
  final int pageIndex;
  final MokuroPage page;
  final String imageDirPath;
  final String? safTreeUri;
  final String? safImageDirRelativePath;
  final String? linkedArchivePath;
  final String? linkedPdfPath;
  final bool debugOverlay;
  final bool autoCrop;
  final bool enableWordOverlays;
  final List<Rect> highlightedRects;

  /// Page the [highlightedRects] belong to; they are drawn only when it
  /// matches [pageIndex].
  final int? highlightedPageIndex;
  final MangaWordTapCallback? onWordTapped;
  final ValueChanged<bool>? onZoomChanged;

  /// The surrounding [PageView]'s controller, for swipe page turns; null in
  /// scroll mode.
  final PageController? pageController;
  final bool animatePageTurns;

  const MangaPageView({
    super.key,
    required this.pageIndex,
    required this.page,
    required this.imageDirPath,
    this.safTreeUri,
    this.safImageDirRelativePath,
    this.linkedArchivePath,
    this.linkedPdfPath,
    this.debugOverlay = false,
    this.autoCrop = false,
    this.enableWordOverlays = true,
    this.highlightedRects = const [],
    this.highlightedPageIndex,
    this.onWordTapped,
    this.onZoomChanged,
    this.pageController,
    this.animatePageTurns = true,
  });

  @override
  ConsumerState<MangaPageView> createState() => _MangaPageViewState();
}

class _MangaPageViewState extends ConsumerState<MangaPageView> {
  Future<Uint8List?>? _linkedArchiveImage;

  @override
  void initState() {
    super.initState();
    _loadLinkedArchiveImage();
  }

  @override
  void didUpdateWidget(covariant MangaPageView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.linkedArchivePath != widget.linkedArchivePath ||
        oldWidget.page.imageFileName != widget.page.imageFileName) {
      _loadLinkedArchiveImage();
    }
  }

  void _loadLinkedArchiveImage() {
    final archivePath = widget.linkedArchivePath;
    _linkedArchiveImage = archivePath == null
        ? null
        : CbzParser.readImageEntryBytesInBackground(
            archivePath,
            widget.page.imageFileName,
            maxBytes: 128 * 1024 * 1024,
          );
  }

  @override
  Widget build(BuildContext context) {
    final colorizeMonochrome = ref.watch(
      readerSettingsProvider.select(
        (settings) => settings.mangaColorizeMonochrome,
      ),
    );
    final lanczos3 = ref.watch(
      readerSettingsProvider.select((settings) => settings.mangaLanczos3),
    );
    final imageContrast = ref.watch(
      readerSettingsProvider.select((settings) => settings.imageContrast),
    );
    final imageGamma = ref.watch(
      readerSettingsProvider.select((settings) => settings.imageGamma),
    );
    final imagePath = '${widget.imageDirPath}/${widget.page.imageFileName}';
    final safImageRelPath =
        widget.safTreeUri != null && widget.safImageDirRelativePath != null
        ? widget.page.imageFileName.startsWith(
                '${widget.safImageDirRelativePath!}/',
              )
              ? widget.page.imageFileName
              : p.posix.join(
                  widget.safImageDirRelativePath!,
                  widget.page.imageFileName,
                )
        : null;

    return MangaZoomViewer(
      pageIndex: widget.pageIndex,
      pageController: widget.pageController,
      animatePageTurns: widget.animatePageTurns,
      onZoomChanged: widget.onZoomChanged,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final containerW = constraints.maxWidth;
          final containerH = constraints.maxHeight;
          final imgW = widget.page.imgWidth.toDouble();
          final imgH = widget.page.imgHeight.toDouble();
          if (imgW == 0 || imgH == 0) {
            // SAF-linked image folders keep the source files in place and
            // avoid reading every full-size image just to cache dimensions.
            // With no OCR overlays or crop geometry, the image provider can
            // still fit the source directly inside the page.
            return _buildImage(
              imagePath,
              safImageRelPath: safImageRelPath,
              fit: BoxFit.contain,
              colorizeMonochrome: colorizeMonochrome,
              lanczos3: lanczos3,
              contrast: imageContrast,
              gamma: imageGamma,
              cacheWidth: (containerW * MediaQuery.devicePixelRatioOf(context))
                  .toInt(),
            );
          }

          // Determine effective region to display.
          final contentBounds = widget.page.contentBounds;
          final useCrop =
              widget.autoCrop &&
              contentBounds != null &&
              widget.page.sourceImageCrop == null;

          final double scale;
          final double displayOffsetX, displayOffsetY;
          final double renderedRegionW, renderedRegionH;
          final double overlayOffsetX, overlayOffsetY;
          final double clipTranslateX, clipTranslateY;

          if (useCrop) {
            final geo = computeCropDisplayGeometry(
              containerW: containerW,
              containerH: containerH,
              imgW: imgW,
              imgH: imgH,
              contentBounds: contentBounds,
            );
            scale = geo.scale;
            displayOffsetX = geo.displayOffsetX;
            displayOffsetY = geo.displayOffsetY;
            renderedRegionW = geo.renderedRegionW;
            renderedRegionH = geo.renderedRegionH;
            overlayOffsetX = geo.overlayOffsetX;
            overlayOffsetY = geo.overlayOffsetY;
            clipTranslateX = geo.clipTranslateX;
            clipTranslateY = geo.clipTranslateY;
          } else {
            scale = math.min(containerW / imgW, containerH / imgH);
            renderedRegionW = imgW * scale;
            renderedRegionH = imgH * scale;
            displayOffsetX = (containerW - renderedRegionW) / 2;
            displayOffsetY = (containerH - renderedRegionH) / 2;
            overlayOffsetX = displayOffsetX;
            overlayOffsetY = displayOffsetY;
            clipTranslateX = 0;
            clipTranslateY = 0;
          }

          final decodeCacheWidth =
              (containerW * MediaQuery.devicePixelRatioOf(context)).toInt();

          return Stack(
            clipBehavior: Clip.hardEdge,
            children: [
              // Base image layer — clipped to show only the content region
              if (useCrop)
                Positioned(
                  left: displayOffsetX,
                  top: displayOffsetY,
                  width: renderedRegionW,
                  height: renderedRegionH,
                  child: ClipRect(
                    child: OverflowBox(
                      maxWidth: imgW * scale,
                      maxHeight: imgH * scale,
                      alignment: Alignment.topLeft,
                      child: Transform.translate(
                        offset: Offset(clipTranslateX, clipTranslateY),
                        child: SizedBox(
                          width: imgW * scale,
                          height: imgH * scale,
                          child: _buildImage(
                            imagePath,
                            safImageRelPath: safImageRelPath,
                            colorizeMonochrome: colorizeMonochrome,
                            lanczos3: lanczos3,
                            contrast: imageContrast,
                            gamma: imageGamma,
                            cacheWidth: decodeCacheWidth,
                          ),
                        ),
                      ),
                    ),
                  ),
                )
              else
                Positioned.fill(
                  child: widget.page.sourceImageCrop == null
                      ? _buildImage(
                          imagePath,
                          safImageRelPath: safImageRelPath,
                          fit: BoxFit.contain,
                          colorizeMonochrome: colorizeMonochrome,
                          lanczos3: lanczos3,
                          contrast: imageContrast,
                          gamma: imageGamma,
                          cacheWidth: decodeCacheWidth,
                        )
                      : _buildSplitImage(
                          imagePath,
                          safImageRelPath: safImageRelPath,
                          cacheWidth: decodeCacheWidth,
                          colorizeMonochrome: colorizeMonochrome,
                          lanczos3: lanczos3,
                          contrast: imageContrast,
                          gamma: imageGamma,
                        ),
                ),

              // Word tap targets (hidden during active OCR)
              if (widget.enableWordOverlays && widget.page.blocks.isNotEmpty)
                MangaWordOverlay(
                  pageIndex: widget.pageIndex,
                  blocks: widget.page.blocks,
                  scale: scale,
                  offsetX: overlayOffsetX,
                  offsetY: overlayOffsetY,
                  debugMode: widget.debugOverlay,
                  onWordTapped: widget.onWordTapped,
                ),

              // Highlighted word bounding box(es) for the active lookup
              if (widget.enableWordOverlays &&
                  widget.highlightedPageIndex == widget.pageIndex &&
                  widget.highlightedRects.isNotEmpty)
                MangaWordHighlightOverlay(
                  rects: widget.highlightedRects,
                  scale: scale,
                  offsetX: overlayOffsetX,
                  offsetY: overlayOffsetY,
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildImage(
    String imagePath, {
    String? safImageRelPath,
    BoxFit fit = BoxFit.fill,
    int? cacheWidth,
    bool colorizeMonochrome = false,
    bool lanczos3 = false,
    double contrast = 1,
    double gamma = 1,
  }) {
    // Retain a little more source detail for the Lanczos reconstruction pass
    // without decoding full-resolution comic pages into memory.
    final processedCacheWidth = cacheWidth == null || !lanczos3
        ? cacheWidth
        : cacheWidth * 2;
    if (widget.linkedArchivePath != null) {
      final future = _linkedArchiveImage;
      if (future == null) return _buildImageError(context);
      return FutureBuilder<Uint8List?>(
        key: ValueKey(
          '${widget.linkedArchivePath}:${widget.page.imageFileName}',
        ),
        future: future,
        builder: (context, snapshot) {
          if (snapshot.hasError) return _buildImageError(context);
          final bytes = snapshot.data;
          if (bytes == null) {
            return const Center(child: CircularProgressIndicator.adaptive());
          }
          return _renderImage(
            ResizeImage.resizeIfNeeded(
              processedCacheWidth,
              null,
              MemoryImage(bytes),
            ),
            fit: fit,
            colorizeMonochrome: colorizeMonochrome,
            lanczos3: lanczos3,
            contrast: contrast,
            gamma: gamma,
            errorBuilder: (_, error, _) => _buildImageError(context),
          );
        },
      );
    }

    final linkedPdfPath = widget.linkedPdfPath;
    if (linkedPdfPath != null) {
      return LinkedPdfPageImage(
        path: linkedPdfPath,
        pageIndex: widget.page.sourcePageIndex ?? widget.pageIndex,
        fit: fit,
        cacheWidth: processedCacheWidth,
        colorizeMonochrome: colorizeMonochrome,
        lanczos3: lanczos3,
        contrast: contrast,
        gamma: gamma,
      );
    }

    if (widget.safTreeUri != null && safImageRelPath != null) {
      return _renderImage(
        ResizeImage.resizeIfNeeded(
          processedCacheWidth,
          null,
          AndroidSafImageProvider(
            treeUri: widget.safTreeUri,
            relativePath: safImageRelPath,
          ),
        ),
        fit: fit,
        colorizeMonochrome: colorizeMonochrome,
        lanczos3: lanczos3,
        contrast: contrast,
        gamma: gamma,
        errorBuilder: (_, error, _) => _buildImageError(context),
      );
    }

    return _renderImage(
      fileImage(File(imagePath), cacheWidth: processedCacheWidth),
      fit: fit,
      colorizeMonochrome: colorizeMonochrome,
      lanczos3: lanczos3,
      contrast: contrast,
      gamma: gamma,
      errorBuilder: (_, error, _) => _buildImageError(context),
    );
  }

  Widget _renderImage(
    ImageProvider provider, {
    required BoxFit fit,
    required bool colorizeMonochrome,
    required bool lanczos3,
    required double contrast,
    required double gamma,
    required ImageErrorWidgetBuilder errorBuilder,
  }) {
    if (colorizeMonochrome || lanczos3 || contrast != 1 || gamma != 1) {
      return ColorizedImage(
        image: provider,
        fit: fit,
        filterQuality: FilterQuality.medium,
        colorizeMonochrome: colorizeMonochrome,
        lanczos3: lanczos3,
        contrast: contrast,
        gamma: gamma,
        errorBuilder: errorBuilder,
      );
    }
    return Image(
      image: provider,
      fit: fit,
      filterQuality: FilterQuality.medium,
      errorBuilder: errorBuilder,
    );
  }

  Widget _buildSplitImage(
    String imagePath, {
    required String? safImageRelPath,
    required int cacheWidth,
    required bool colorizeMonochrome,
    required bool lanczos3,
    required double contrast,
    required double gamma,
  }) {
    final crop = widget.page.sourceImageCrop!;
    final sourceWidth = widget.page.splitImageWidth!.toDouble();
    return LayoutBuilder(
      builder: (context, constraints) {
        final scale = math.min(
          constraints.maxWidth / crop.width,
          constraints.maxHeight / crop.height,
        );
        final shownWidth = crop.width * scale;
        final shownHeight = crop.height * scale;
        final left =
            (constraints.maxWidth - shownWidth) / 2 - crop.left * scale;
        final top = (constraints.maxHeight - shownHeight) / 2;
        return ClipRect(
          child: Stack(
            children: [
              Positioned(
                left: left,
                top: top,
                width: sourceWidth * scale,
                height: widget.page.imgHeight * scale,
                child: _buildImage(
                  imagePath,
                  safImageRelPath: safImageRelPath,
                  fit: BoxFit.fill,
                  colorizeMonochrome: colorizeMonochrome,
                  lanczos3: lanczos3,
                  contrast: contrast,
                  gamma: gamma,
                  cacheWidth:
                      (sourceWidth * MediaQuery.devicePixelRatioOf(context))
                          .toInt(),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildImageError(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.broken_image, size: 48),
          const SizedBox(height: 8),
          Text(
            'Could not load image',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}
