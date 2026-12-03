import 'dart:ui' show Rect;

import 'package:mekuru/features/manga/data/models/mokuro_models.dart';

/// Returns the virtual page list used by the manga viewer. Wide source images
/// become two clipped views of the same file; no image bytes are copied.
MokuroBook splitWideMangaPages(MokuroBook book, {required bool isRtl}) {
  final pages = <MokuroPage>[];
  for (final source in book.pages) {
    if (source.imgWidth <= source.imgHeight || source.imgHeight <= 0) {
      pages.add(source);
      continue;
    }
    final splitX = source.imgWidth / 2;
    final crops = <(int, Rect)>[
      (0, Rect.fromLTRB(0, 0, splitX, source.imgHeight.toDouble())),
      (
        1,
        Rect.fromLTRB(
          splitX,
          0,
          source.imgWidth.toDouble(),
          source.imgHeight.toDouble(),
        ),
      ),
    ];
    final orderedCrops = isRtl ? crops.reversed : crops;
    for (final (part, crop) in orderedCrops) {
      pages.add(
        MokuroPage(
          pageIndex: pages.length,
          imageFileName: source.imageFileName,
          imgWidth: crop.width.round(),
          imgHeight: source.imgHeight,
          blocks: _cropBlocks(source.blocks, crop),
          contentBounds: _cropBounds(source.contentBounds, crop),
          ocr: source.ocr,
          segmentationDictionary: source.segmentationDictionary,
          sourcePageIndex: source.pageIndex,
          sourceImageCrop: crop,
          splitPart: part,
          splitImageWidth: source.imgWidth,
        ),
      );
    }
  }
  return book.copyWith(pages: pages);
}

int virtualPageForSource(
  List<MokuroPage> pages,
  int sourcePageIndex, {
  int? splitPart,
}) {
  for (var index = 0; index < pages.length; index++) {
    final page = pages[index];
    if ((page.sourcePageIndex ?? page.pageIndex) == sourcePageIndex &&
        (splitPart == null || page.splitPart == splitPart)) {
      return index;
    }
  }
  final fallback = pages.indexWhere(
    (page) => (page.sourcePageIndex ?? page.pageIndex) == sourcePageIndex,
  );
  return fallback < 0 ? 0 : fallback;
}

int sourcePageForVirtual(List<MokuroPage> pages, int virtualPageIndex) {
  if (virtualPageIndex < 0 || virtualPageIndex >= pages.length) return 0;
  return pages[virtualPageIndex].sourcePageIndex ??
      pages[virtualPageIndex].pageIndex;
}

Rect? _cropBounds(Rect? bounds, Rect crop) {
  if (bounds == null) return null;
  final overlap = bounds.intersect(crop);
  if (overlap.isEmpty) return null;
  return Rect.fromLTRB(
    overlap.left - crop.left,
    overlap.top,
    overlap.right - crop.left,
    overlap.bottom,
  );
}

List<MokuroTextBlock> _cropBlocks(List<MokuroTextBlock> blocks, Rect crop) {
  final result = <MokuroTextBlock>[];
  for (final block in blocks) {
    if (block.box.length < 4) continue;
    final box = Rect.fromLTRB(
      block.box[0],
      block.box[1],
      block.box[2],
      block.box[3],
    );
    final overlap = box.intersect(crop);
    if (overlap.isEmpty) continue;
    final lines = <String>[];
    final linesCoords = <List<List<double>>>[];
    for (var i = 0; i < block.lines.length; i++) {
      final coords = i < block.linesCoords.length
          ? block.linesCoords[i]
          : const <List<double>>[];
      final xs = [
        for (final point in coords)
          if (point.isNotEmpty) point.first,
      ];
      if (xs.isNotEmpty) {
        final minX = xs.reduce((a, b) => a < b ? a : b);
        final maxX = xs.reduce((a, b) => a > b ? a : b);
        if (minX >= crop.right || maxX <= crop.left) continue;
      }
      lines.add(block.lines[i]);
      linesCoords.add([
        for (final point in coords)
          if (point.length >= 2)
            [
              (point[0] - crop.left).clamp(0.0, crop.width).toDouble(),
              point[1],
            ],
      ]);
    }
    result.add(
      MokuroTextBlock(
        box: [
          overlap.left - crop.left,
          overlap.top,
          overlap.right - crop.left,
          overlap.bottom,
        ],
        vertical: block.vertical,
        fontSize: block.fontSize,
        linesCoords: linesCoords,
        lines: lines,
        words: [
          for (final word in block.words)
            if (!_intersect(word.boundingBox, crop).isEmpty)
              word.copyWith(
                boundingBox: _translatedIntersection(word.boundingBox, crop),
              ),
        ],
      ),
    );
  }
  return result;
}

Rect _intersect(Rect a, Rect b) => a.intersect(b);

Rect _translatedIntersection(Rect value, Rect crop) {
  final overlap = value.intersect(crop);
  return Rect.fromLTRB(
    overlap.left - crop.left,
    overlap.top,
    overlap.right - crop.left,
    overlap.bottom,
  );
}
