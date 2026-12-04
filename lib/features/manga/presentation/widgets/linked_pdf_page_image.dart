import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:mekuru/features/manga/data/services/pdf_pages.dart';
import 'package:mekuru/features/manga/presentation/widgets/colorized_image.dart';

/// A page rasterized from the source PDF only while it is visible.
class LinkedPdfPageImage extends StatefulWidget {
  const LinkedPdfPageImage({
    super.key,
    required this.path,
    required this.pageIndex,
    required this.fit,
    this.cacheWidth,
    this.colorizeMonochrome = false,
    this.lanczos3 = false,
    this.contrast = 1,
    this.gamma = 1,
  });

  final String path;
  final int pageIndex;
  final BoxFit fit;
  final int? cacheWidth;
  final bool colorizeMonochrome;
  final bool lanczos3;
  final double contrast;
  final double gamma;

  @override
  State<LinkedPdfPageImage> createState() => _LinkedPdfPageImageState();
}

class _LinkedPdfPageImageState extends State<LinkedPdfPageImage> {
  static const _renderWidth = 1600;
  late Future<Uint8List> _image;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant LinkedPdfPageImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path ||
        oldWidget.pageIndex != widget.pageIndex) {
      _load();
    }
  }

  void _load() {
    _image = LinkedPdfPageSource.render(
      widget.path,
      widget.pageIndex,
      widthPx: _renderWidth,
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List>(
    future: _image,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return const Center(child: Icon(Icons.broken_image_outlined, size: 48));
      }
      final bytes = snapshot.data;
      if (bytes == null) {
        return const Center(child: CircularProgressIndicator.adaptive());
      }
      final image = ResizeImage.resizeIfNeeded(
        widget.lanczos3 && widget.cacheWidth != null
            ? widget.cacheWidth! * 2
            : widget.cacheWidth,
        null,
        MemoryImage(bytes),
      );
      if (widget.colorizeMonochrome ||
          widget.lanczos3 ||
          widget.contrast != 1 ||
          widget.gamma != 1) {
        return ColorizedImage(
          image: image,
          fit: widget.fit,
          filterQuality: FilterQuality.medium,
          colorizeMonochrome: widget.colorizeMonochrome,
          lanczos3: widget.lanczos3,
          contrast: widget.contrast,
          gamma: widget.gamma,
          errorBuilder: (_, _, _) =>
              const Center(child: Icon(Icons.broken_image_outlined, size: 48)),
        );
      }
      return Image(
        image: image,
        fit: widget.fit,
        filterQuality: FilterQuality.medium,
        errorBuilder: (_, _, _) =>
            const Center(child: Icon(Icons.broken_image_outlined, size: 48)),
      );
    },
  );
}
