import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:mekuru/l10n/l10n.dart';

/// Pinch zoom for EPUB text and mixed pages, using a temporary in-memory
/// capture of the rendered viewport rather than reflowing the EPUB.
class EpubPageSnapshotZoomView extends StatefulWidget {
  const EpubPageSnapshotZoomView({
    super.key,
    required this.bytes,
    this.initialScale = 1,
  });

  final Uint8List bytes;
  final double initialScale;

  @override
  State<EpubPageSnapshotZoomView> createState() =>
      _EpubPageSnapshotZoomViewState();
}

class _EpubPageSnapshotZoomViewState extends State<EpubPageSnapshotZoomView> {
  late final MemoryImage _image = MemoryImage(widget.bytes);
  late final TransformationController _transformationController;

  @override
  void initState() {
    super.initState();
    final scale = widget.initialScale.clamp(1.0, 5.0).toDouble();
    _transformationController = TransformationController(
      Matrix4.identity()..scaleByDouble(scale, scale, 1, 1),
    );
  }

  @override
  void dispose() {
    _transformationController.dispose();
    unawaited(_image.evict().then<void>((_) {}));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          LayoutBuilder(
            builder: (context, constraints) => InteractiveViewer(
              alignment: Alignment.center,
              transformationController: _transformationController,
              minScale: 1,
              maxScale: 8,
              boundaryMargin: const EdgeInsets.all(80),
              child: SizedBox(
                width: constraints.maxWidth,
                height: constraints.maxHeight,
                child: Image(
                  image: _image,
                  fit: BoxFit.contain,
                  filterQuality: FilterQuality.high,
                ),
              ),
            ),
          ),
          Positioned(
            top: MediaQuery.paddingOf(context).top + 8,
            left: 8,
            child: IconButton.filledTonal(
              tooltip: context.l10n.commonClose,
              onPressed: () => Navigator.of(context).maybePop(),
              icon: const Icon(Icons.close),
            ),
          ),
        ],
      ),
    );
  }
}
