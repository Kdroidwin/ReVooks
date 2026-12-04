import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:mekuru/core/platform/image_convert.dart';
import 'package:mekuru/features/manga/presentation/widgets/colorized_image.dart';
import 'package:mekuru/features/reader/data/services/epub_image_zoom.dart';
import 'package:mekuru/l10n/l10n.dart';
import 'package:mekuru/shared/utils/haptics.dart';

/// Full-screen viewer for an EPUB image, opened by a long press: the
/// [images] (two for a spread's halves, left first) side by side at one
/// height, fitted to the screen, pinch to zoom. A tap closes it. It buzzes
/// as it opens: a long press that finds nothing to show stays quiet.
class EpubImageZoomView extends StatefulWidget {
  const EpubImageZoomView({
    super.key,
    required this.images,
    this.initialScale = 1,
    this.imageContrast = 1,
    this.imageGamma = 1,
    this.onBubbleMagnifier,
  });

  final List<ZoomImage> images;
  final double initialScale;
  final double imageContrast;
  final double imageGamma;
  final VoidCallback? onBubbleMagnifier;

  @override
  State<EpubImageZoomView> createState() => _EpubImageZoomViewState();
}

class _EpubImageZoomViewState extends State<EpubImageZoomView> {
  late final TransformationController _transformationController;

  @override
  void initState() {
    super.initState();
    AppHaptics.medium();
    final scale = widget.initialScale.clamp(1.0, 5.0).toDouble();
    _transformationController = TransformationController(
      Matrix4.identity()..scaleByDouble(scale, scale, 1, 1),
    );
  }

  @override
  void dispose() {
    _transformationController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final images = widget.images;
    final height = images.map((i) => i.height).reduce(max).toDouble();
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          Semantics(
            label: context.l10n.commonClose,
            button: true,
            child: GestureDetector(
              onTap: () => Navigator.of(context).pop(),
              child: InteractiveViewer(
                alignment: Alignment.center,
                transformationController: _transformationController,
                maxScale: 5,
                child: Center(
                  child: FittedBox(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final image in images)
                          SizedBox(
                            width: image.width * height / image.height,
                            height: height,
                            child:
                                widget.imageContrast != 1 ||
                                    widget.imageGamma != 1
                                ? ColorizedImage(
                                    image: fileImage(File(image.path)),
                                    fit: BoxFit.contain,
                                    colorizeMonochrome: false,
                                    lanczos3: false,
                                    contrast: widget.imageContrast,
                                    gamma: widget.imageGamma,
                                  )
                                : Image(
                                    image: fileImage(File(image.path)),
                                    fit: BoxFit.contain,
                                  ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (widget.onBubbleMagnifier != null)
            Positioned(
              right: 16,
              bottom: MediaQuery.paddingOf(context).bottom + 20,
              child: FloatingActionButton.extended(
                heroTag: 'epub-bubble-magnifier',
                tooltip: context.l10n.readerEpubBubbleMagnifier,
                onPressed: widget.onBubbleMagnifier,
                icon: const Icon(Icons.chat_bubble_outline),
                label: Text(context.l10n.readerEpubBubbleMagnifier),
              ),
            ),
        ],
      ),
    );
  }
}
