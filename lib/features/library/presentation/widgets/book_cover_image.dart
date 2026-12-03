import 'dart:io';

import 'package:flutter/material.dart';
import 'package:mekuru/core/database/database_provider.dart';
import 'package:mekuru/core/platform/android_saf_service.dart';
import 'package:mekuru/core/platform/image_convert.dart';
import 'package:mekuru/shared/widgets/android_saf_image.dart';

/// Decode width in device pixels for a cover laid out at [logicalWidth].
///
/// `cacheWidth` is part of the image cache key, so a value tracking the
/// laid-out width exactly makes every distinct size a cache miss — and any
/// animation that resizes a cover (the folder hero flight) re-decodes it
/// every frame, which reads as flashing. Snapping to 128px buckets keeps
/// the key stable while a cover is resized, at a few percent of extra
/// decoded pixels.
int coverDecodeWidth(double logicalWidth, double devicePixelRatio) {
  const bucket = 128;
  final pixels = (logicalWidth * devicePixelRatio).ceil();
  return ((pixels / bucket).ceil() * bucket).clamp(bucket, 4096);
}

/// A book's cover image with one bounded decode, falling back to a titled
/// placeholder when the cover is missing or fails to decode.
///
/// Handles both Android SAF content URIs and plain file paths, and decodes
/// at the laid-out width to keep memory usage bounded.
class BookCoverImage extends StatelessWidget {
  const BookCoverImage({super.key, required this.book});

  final Book book;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final coverPath = book.coverImagePath;
    if (coverPath == null) return _buildPlaceholder(theme);
    final plainFill = ColoredBox(
      color: theme.colorScheme.surfaceContainerHighest,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final dpr = MediaQuery.devicePixelRatioOf(context);
        final tileCacheWidth = coverDecodeWidth(constraints.maxWidth, dpr);
        if (AndroidSafService.isContentUri(coverPath)) {
          return Stack(
            fit: StackFit.expand,
            children: [
              plainFill,
              AndroidSafImage(
                uri: coverPath,
                fit: BoxFit.fitHeight,
                cacheWidth: tileCacheWidth,
                gaplessPlayback: true,
                errorBuilder: (_, _, _) => _buildPlaceholder(theme),
              ),
            ],
          );
        }

        final coverFile = File(coverPath);
        return Stack(
          fit: StackFit.expand,
          children: [
            plainFill,
            Image(
              image: fileImage(coverFile, cacheWidth: tileCacheWidth),
              fit: BoxFit.fitHeight,
              // Keep the previous frame while a new decode size resolves
              // instead of blanking; see [coverDecodeWidth].
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => _buildPlaceholder(theme),
            ),
          ],
        );
      },
    );
  }

  Widget _buildPlaceholder(ThemeData theme) {
    return Container(
      color: theme.colorScheme.surfaceContainerHighest,
      child: LayoutBuilder(
        builder: (context, constraints) {
          // Icon + title need a grid tile's worth of height. Folder
          // previews and the folder app-bar thumbnail render covers far
          // smaller, where the title would overflow — drop it and scale
          // the icon there. Full-size tiles are unaffected.
          final showTitle = constraints.maxHeight >= 96;
          final iconSize = showTitle
              ? 32.0
              : (constraints.maxHeight * 0.4).clamp(10.0, 32.0);
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.menu_book,
                  size: iconSize,
                  color: theme.colorScheme.onSurfaceVariant.withValues(
                    alpha: 0.5,
                  ),
                ),
                if (showTitle) ...[
                  const SizedBox(height: 4),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                      book.title,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );
  }
}
