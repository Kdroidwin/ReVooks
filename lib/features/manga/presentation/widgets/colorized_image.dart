import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// Draws a monochrome page through the bundled four-tone colorization shader.
class ColorizedImage extends StatefulWidget {
  const ColorizedImage({
    super.key,
    required this.image,
    required this.fit,
    this.alignment = Alignment.center,
    this.filterQuality = FilterQuality.medium,
    this.colorizeMonochrome = true,
    this.lanczos3 = false,
    this.contrast = 1,
    this.gamma = 1,
    this.errorBuilder,
  });

  final ImageProvider image;
  final BoxFit fit;
  final Alignment alignment;
  final FilterQuality filterQuality;
  final bool colorizeMonochrome;
  final bool lanczos3;
  final double contrast;
  final double gamma;
  final ImageErrorWidgetBuilder? errorBuilder;

  @override
  State<ColorizedImage> createState() => _ColorizedImageState();
}

class _ColorizedImageState extends State<ColorizedImage> {
  static const _shaderAsset = 'assets/shaders/manga_colorize.frag';
  static final Future<ui.FragmentProgram> _program =
      ui.FragmentProgram.fromAsset(_shaderAsset);

  ImageStream? _imageStream;
  ImageStreamListener? _imageListener;
  ImageInfo? _imageInfo;
  Object? _imageError;
  ui.FragmentShader? _resolvedShader;
  late final Future<ui.FragmentShader> _shader = _program.then((program) {
    final shader = program.fragmentShader();
    if (mounted) {
      _resolvedShader = shader;
    } else {
      shader.dispose();
    }
    return shader;
  });

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolveImage();
  }

  @override
  void didUpdateWidget(covariant ColorizedImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.image != widget.image) _resolveImage();
  }

  void _resolveImage() {
    final stream = widget.image.resolve(createLocalImageConfiguration(context));
    if (_imageStream?.key == stream.key) return;
    if (_imageStream != null && _imageListener != null) {
      _imageStream!.removeListener(_imageListener!);
    }
    _disposeImageAfterFrame(_imageInfo);
    _imageInfo = null;
    _imageStream = stream;
    _imageError = null;
    _imageListener = ImageStreamListener(
      (info, _) {
        if (!mounted) {
          info.dispose();
          return;
        }
        final previous = _imageInfo;
        setState(() => _imageInfo = info);
        _disposeImageAfterFrame(previous);
      },
      onError: (error, _) {
        if (!mounted) return;
        _disposeImageAfterFrame(_imageInfo);
        setState(() {
          _imageInfo = null;
          _imageError = error;
        });
      },
    );
    stream.addListener(_imageListener!);
  }

  void _disposeImageAfterFrame(ImageInfo? imageInfo) {
    if (imageInfo == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => imageInfo.dispose());
  }

  @override
  void dispose() {
    if (_imageStream != null && _imageListener != null) {
      _imageStream!.removeListener(_imageListener!);
    }
    _imageInfo?.dispose();
    _resolvedShader?.dispose();
    super.dispose();
  }

  Widget _fallback(Object error) =>
      widget.errorBuilder?.call(context, error, null) ??
      const Center(child: Icon(Icons.broken_image_outlined, size: 48));

  @override
  Widget build(BuildContext context) {
    final image = _imageInfo?.image;
    final error = _imageError;
    if (error != null) return _fallback(error);
    if (image == null) {
      return const Center(child: CircularProgressIndicator.adaptive());
    }

    return FutureBuilder<ui.FragmentShader>(
      future: _shader,
      builder: (context, snapshot) {
        final shader = snapshot.data;
        if (snapshot.hasError || shader == null) {
          return Image(
            image: widget.image,
            fit: widget.fit,
            alignment: widget.alignment,
            filterQuality: widget.filterQuality,
            errorBuilder: widget.errorBuilder,
          );
        }
        return CustomPaint(
          painter: _ColorizedImagePainter(
            image: image,
            shader: shader,
            fit: widget.fit,
            alignment: widget.alignment,
            devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
            colorizeMonochrome: widget.colorizeMonochrome,
            lanczos3: widget.lanczos3,
            contrast: widget.contrast,
            gamma: widget.gamma,
          ),
          child: const SizedBox.expand(),
        );
      },
    );
  }
}

class _ColorizedImagePainter extends CustomPainter {
  const _ColorizedImagePainter({
    required this.image,
    required this.shader,
    required this.fit,
    required this.alignment,
    required this.devicePixelRatio,
    required this.colorizeMonochrome,
    required this.lanczos3,
    required this.contrast,
    required this.gamma,
  });

  final ui.Image image;
  final ui.FragmentShader shader;
  final BoxFit fit;
  final Alignment alignment;
  final double devicePixelRatio;
  final bool colorizeMonochrome;
  final bool lanczos3;
  final double contrast;
  final double gamma;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final inputSize = Size(image.width.toDouble(), image.height.toDouble());
    final fitted = applyBoxFit(fit, inputSize, size);
    final source = alignment.inscribe(fitted.source, Offset.zero & inputSize);
    final destination = alignment.inscribe(
      fitted.destination,
      Offset.zero & size,
    );

    shader.setImageSampler(0, image);
    shader.setFloat(0, size.width);
    shader.setFloat(1, size.height);
    shader.setFloat(2, destination.left);
    shader.setFloat(3, destination.top);
    shader.setFloat(4, destination.width);
    shader.setFloat(5, destination.height);
    shader.setFloat(6, source.left / image.width);
    shader.setFloat(7, source.top / image.height);
    shader.setFloat(8, source.width / image.width);
    shader.setFloat(9, source.height / image.height);
    shader.setFloat(10, image.width.toDouble());
    shader.setFloat(11, image.height.toDouble());
    shader.setFloat(12, devicePixelRatio);
    shader.setFloat(13, lanczos3 ? 1 : 0);
    shader.setFloat(14, colorizeMonochrome ? 1 : 0);
    shader.setFloat(15, contrast);
    shader.setFloat(16, gamma);
    canvas.drawRect(Offset.zero & size, Paint()..shader = shader);
  }

  @override
  bool shouldRepaint(covariant _ColorizedImagePainter oldDelegate) =>
      image != oldDelegate.image ||
      shader != oldDelegate.shader ||
      fit != oldDelegate.fit ||
      alignment != oldDelegate.alignment ||
      devicePixelRatio != oldDelegate.devicePixelRatio ||
      colorizeMonochrome != oldDelegate.colorizeMonochrome ||
      lanczos3 != oldDelegate.lanczos3 ||
      contrast != oldDelegate.contrast ||
      gamma != oldDelegate.gamma;
}
