import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:mekuru/core/platform/android_saf_service.dart';
import 'package:mekuru/features/manga/data/models/mokuro_models.dart';
import 'package:mekuru/features/manga/data/services/cbz_parser.dart';
import 'package:mekuru/features/manga/data/services/pdf_pages.dart';
import 'package:mekuru/features/manga/presentation/widgets/colorized_image.dart';
import 'package:mekuru/l10n/l10n.dart';
import 'package:mekuru/shared/widgets/android_saf_image.dart';
import 'package:path/path.dart' as p;

Future<void> showMangaBubbleMagnifier(
  BuildContext context,
  MokuroBook book,
  Iterable<int> visiblePageIndexes, {
  double imageContrast = 1,
  double imageGamma = 1,
}) async {
  final entries = <({MokuroPage page, MokuroTextBlock block})>[];
  final fallbackPages = <MokuroPage>[];
  for (final index in visiblePageIndexes.toSet()) {
    if (index < 0 || index >= book.pages.length) continue;
    final page = book.pages[index];
    var hasMagnifiableText = false;
    for (final block in page.blocks) {
      if (block.box.length >= 4 && block.fullText.trim().isNotEmpty) {
        entries.add((page: page, block: block));
        hasMagnifiableText = true;
      }
    }
    if (!hasMagnifiableText) fallbackPages.add(page);
  }
  final magnifierEntries = <({MokuroPage page, MokuroTextBlock? block})>[
    ...entries,
    for (final page in fallbackPages) (page: page, block: null),
  ];
  if (magnifierEntries.isEmpty || !context.mounted) return;

  Future<void>? magnifierDialog;
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) => SafeArea(
      child: SizedBox(
        height: MediaQuery.sizeOf(sheetContext).height * 0.72,
        child: Column(
          children: [
            ListTile(title: Text(context.l10n.mangaBubbleMagnifierTitle)),
            const Divider(height: 1),
            Expanded(
              child: ListView.builder(
                itemCount: magnifierEntries.length,
                itemBuilder: (context, index) {
                  final entry = magnifierEntries[index];
                  return ListTile(
                    leading: Icon(
                      entry.block == null
                          ? Icons.zoom_in_map
                          : Icons.chat_bubble_outline,
                    ),
                    title: Text(
                      entry.block?.fullText.trim() ??
                          context.l10n.readerPageOf(
                            page: entry.page.pageIndex + 1,
                            total: book.pages.length,
                          ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: entry.block == null
                        ? null
                        : Text(
                            context.l10n.readerPageOf(
                              page: entry.page.pageIndex + 1,
                              total: book.pages.length,
                            ),
                          ),
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      // Keep the call alive until this dialog closes. EPUB
                      // magnification uses a temporary extracted image dir;
                      // its owner cleans that directory after this future
                      // resolves.
                      magnifierDialog = showDialog<void>(
                        context: context,
                        builder: (_) => _BubbleMagnifierDialog(
                          book: book,
                          page: entry.page,
                          block: entry.block,
                          imageContrast: imageContrast,
                          imageGamma: imageGamma,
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
    ),
  );
  final dialog = magnifierDialog;
  if (dialog != null) await dialog;
}

class _BubbleMagnifierDialog extends StatelessWidget {
  const _BubbleMagnifierDialog({
    required this.book,
    required this.page,
    required this.block,
    required this.imageContrast,
    required this.imageGamma,
  });

  final MokuroBook book;
  final MokuroPage page;
  final MokuroTextBlock? block;
  final double imageContrast;
  final double imageGamma;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return Dialog(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    context.l10n.mangaBubbleMagnifierTitle,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                IconButton(
                  tooltip: context.l10n.commonClose,
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            SizedBox(
              width: size.width * 0.82,
              height: size.height * 0.58,
              child: InteractiveViewer(
                minScale: 1,
                maxScale: 6,
                child: _BubbleCropImage(
                  book: book,
                  page: page,
                  block: block,
                  imageContrast: imageContrast,
                  imageGamma: imageGamma,
                ),
              ),
            ),
            const SizedBox(height: 12),
            if (block != null)
              Text(
                block!.fullText,
                maxLines: 5,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
              ),
          ],
        ),
      ),
    );
  }
}

class _BubbleCropImage extends StatefulWidget {
  const _BubbleCropImage({
    required this.book,
    required this.page,
    required this.block,
    required this.imageContrast,
    required this.imageGamma,
  });

  final MokuroBook book;
  final MokuroPage page;
  final MokuroTextBlock? block;
  final double imageContrast;
  final double imageGamma;

  @override
  State<_BubbleCropImage> createState() => _BubbleCropImageState();
}

class _BubbleCropImageState extends State<_BubbleCropImage> {
  Future<Uint8List?>? _sourceBytes;

  @override
  void initState() {
    super.initState();
    _loadSourceBytes();
  }

  void _loadSourceBytes() {
    final archivePath = widget.book.linkedArchiveFilePath;
    if (archivePath != null) {
      _sourceBytes = CbzParser.readImageEntryBytes(
        archivePath,
        widget.page.imageFileName,
        maxBytes: 128 * 1024 * 1024,
      );
      return;
    }
    final pdfPath = widget.book.linkedPdfFilePath;
    if (pdfPath != null) {
      _sourceBytes = LinkedPdfPageSource.render(
        pdfPath,
        widget.page.sourcePageIndex ?? widget.page.pageIndex,
        widthPx: 2400,
      );
      return;
    }
    final safRelativePath = widget.book.safImagePathFor(widget.page);
    final treeUri = widget.book.safTreeUri;
    if (safRelativePath != null && treeUri != null) {
      _sourceBytes = AndroidSafService.readBytesFromTreePath(
        treeUri,
        safRelativePath,
      );
      return;
    }
    _sourceBytes = _readLocalImageBytes();
  }

  Future<Uint8List?> _readLocalImageBytes() async {
    final source = File(
      p.join(widget.book.imageDirPath, widget.page.imageFileName),
    );
    if (!await source.exists() || await source.length() > 128 * 1024 * 1024) {
      return null;
    }
    return source.readAsBytes();
  }

  @override
  Widget build(BuildContext context) {
    final future = _sourceBytes;
    if (future == null) return _buildCrop(context, null);
    return FutureBuilder<Uint8List?>(
      future: future,
      builder: (context, snapshot) {
        if (snapshot.hasError ||
            (snapshot.connectionState == ConnectionState.done &&
                snapshot.data == null)) {
          return const Center(child: Icon(Icons.broken_image_outlined));
        }
        final bytes = snapshot.data;
        if (bytes == null) {
          return const Center(child: CircularProgressIndicator.adaptive());
        }
        return _buildCrop(context, bytes);
      },
    );
  }

  Widget _buildCrop(BuildContext context, Uint8List? bytes) {
    final page = widget.page;
    final dimensions = page.imgWidth > 0 && page.imgHeight > 0
        ? null
        : bytes == null
        ? null
        : (readSafeImageDimensionsFromBytes(bytes) ??
              readImageDimensionsFromBytes(bytes));
    final imageWidth =
        (page.imgWidth > 0 ? page.imgWidth : dimensions?.width ?? 0).toDouble();
    final imageHeight =
        (page.imgHeight > 0 ? page.imgHeight : dimensions?.height ?? 0)
            .toDouble();
    if (imageWidth <= 0 || imageHeight <= 0) {
      return const Center(child: Icon(Icons.broken_image_outlined));
    }
    final box = widget.block?.box;
    final left = box == null
        ? 0.0
        : box[0].clamp(0.0, math.max(0.0, imageWidth - 1)).toDouble();
    final top = box == null
        ? 0.0
        : box[1].clamp(0.0, math.max(0.0, imageHeight - 1)).toDouble();
    final right = box == null
        ? imageWidth
        : box[2].clamp(left + 1, imageWidth).toDouble();
    final bottom = box == null
        ? imageHeight
        : box[3].clamp(top + 1, imageHeight).toDouble();
    final paddingX = box == null
        ? 0.0
        : math.max(8.0, (right - left) * 0.14).toDouble();
    final paddingY = box == null
        ? 0.0
        : math.max(8.0, (bottom - top) * 0.14).toDouble();
    final cropLeft = math.max(0.0, left - paddingX).toDouble();
    final cropTop = math.max(0.0, top - paddingY).toDouble();
    final cropRight = math.min(imageWidth, right + paddingX).toDouble();
    final cropBottom = math.min(imageHeight, bottom + paddingY).toDouble();
    final cropWidth = math.max(1.0, cropRight - cropLeft).toDouble();
    final cropHeight = math.max(1.0, cropBottom - cropTop).toDouble();

    return LayoutBuilder(
      builder: (context, constraints) {
        final scale = math
            .min(
              constraints.maxWidth / cropWidth,
              constraints.maxHeight / cropHeight,
            )
            .toDouble();
        final displayWidth = imageWidth * scale;
        final displayHeight = imageHeight * scale;
        final imageLeft =
            (constraints.maxWidth - cropWidth * scale) / 2 - cropLeft * scale;
        final imageTop =
            (constraints.maxHeight - cropHeight * scale) / 2 - cropTop * scale;
        // The crop is shown enlarged by InteractiveViewer. Decoding only to
        // the on-screen page width made the crop blurry as soon as it was
        // zoomed. Keep enough source pixels for the maximum zoom, with a
        // bounded decoded area so very large scans cannot exhaust memory.
        final dpr = MediaQuery.devicePixelRatioOf(context);
        final desiredWidth = math.min(
          imageWidth,
          (displayWidth * dpr * 6).ceilToDouble(),
        );
        final desiredHeight = desiredWidth * imageHeight / imageWidth;
        final pixelScale = math.min(
          1.0,
          math.min(
            math.min(8192 / desiredWidth, 8192 / desiredHeight),
            math.sqrt(32000000 / (desiredWidth * desiredHeight)),
          ),
        );
        final cacheWidth = (desiredWidth * pixelScale)
            .ceil()
            .clamp(1, 8192)
            .toInt();
        final cacheHeight = (desiredHeight * pixelScale)
            .ceil()
            .clamp(1, 8192)
            .toInt();

        Widget image;
        if (bytes != null) {
          final provider = ResizeImage.resizeIfNeeded(
            cacheWidth,
            cacheHeight,
            MemoryImage(bytes),
          );
          image = widget.imageContrast != 1 || widget.imageGamma != 1
              ? ColorizedImage(
                  image: provider,
                  fit: BoxFit.fill,
                  colorizeMonochrome: false,
                  lanczos3: false,
                  contrast: widget.imageContrast,
                  gamma: widget.imageGamma,
                )
              : Image(
                  image: provider,
                  width: displayWidth,
                  height: displayHeight,
                  fit: BoxFit.fill,
                  filterQuality: FilterQuality.high,
                );
        } else {
          final safRelativePath = widget.book.safImagePathFor(page);
          final ImageProvider<Object> provider =
              widget.book.safTreeUri != null && safRelativePath != null
              ? AndroidSafImageProvider(
                  treeUri: widget.book.safTreeUri,
                  relativePath: safRelativePath,
                )
              : FileImage(
                  File(p.join(widget.book.imageDirPath, page.imageFileName)),
                );
          final resized = ResizeImage.resizeIfNeeded(
            cacheWidth,
            cacheHeight,
            provider,
          );
          image = widget.imageContrast != 1 || widget.imageGamma != 1
              ? ColorizedImage(
                  image: resized,
                  fit: BoxFit.fill,
                  colorizeMonochrome: false,
                  lanczos3: false,
                  contrast: widget.imageContrast,
                  gamma: widget.imageGamma,
                  errorBuilder: (_, _, _) =>
                      const Center(child: Icon(Icons.broken_image_outlined)),
                )
              : Image(
                  image: resized,
                  width: displayWidth,
                  height: displayHeight,
                  fit: BoxFit.fill,
                  filterQuality: FilterQuality.high,
                  errorBuilder: (_, _, _) =>
                      const Center(child: Icon(Icons.broken_image_outlined)),
                );
        }

        return ClipRect(
          child: Stack(
            children: [
              Positioned(
                left: imageLeft,
                top: imageTop,
                width: displayWidth,
                height: displayHeight,
                child: image,
              ),
            ],
          ),
        );
      },
    );
  }
}
