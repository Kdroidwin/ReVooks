import 'dart:io';
import 'dart:typed_data';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mekuru/core/platform/image_convert.dart';
import 'package:mekuru/features/manga/data/models/mokuro_models.dart';
import 'package:mekuru/features/manga/data/services/cbz_parser.dart';
import 'package:mekuru/features/manga/data/services/pdf_pages.dart';
import 'package:mekuru/shared/widgets/android_saf_image.dart';

/// Small, on-demand seek thumbnail. It reads the original page source and
/// decodes only thumbnail-sized pixels; it never writes a page copy.
class MangaSeekPagePreview extends StatefulWidget {
  const MangaSeekPagePreview({
    super.key,
    required this.book,
    required this.pageIndex,
  });

  final MokuroBook book;
  final int pageIndex;

  @override
  State<MangaSeekPagePreview> createState() => _MangaSeekPagePreviewState();
}

class _MangaSeekPagePreviewState extends State<MangaSeekPagePreview> {
  Future<Uint8List?>? _archiveBytes;
  Future<Uint8List>? _pdfBytes;
  Timer? _pageChangeDebounce;
  DateTime? _lastExpensiveLoadAt;
  late int _displayedPageIndex;

  bool get _isExpensiveSource =>
      widget.book.linkedArchiveFilePath != null ||
      widget.book.linkedPdfFilePath != null;

  @override
  void initState() {
    super.initState();
    _displayedPageIndex = widget.pageIndex;
    if (_isExpensiveSource) _lastExpensiveLoadAt = DateTime.now();
    _loadPage(_displayedPageIndex);
  }

  @override
  void didUpdateWidget(covariant MangaSeekPagePreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    final sourceChanged =
        oldWidget.book.title != widget.book.title ||
        oldWidget.book.imageDirPath != widget.book.imageDirPath ||
        oldWidget.book.safTreeUri != widget.book.safTreeUri ||
        oldWidget.book.linkedArchiveFilePath !=
            widget.book.linkedArchiveFilePath ||
        oldWidget.book.linkedPdfFilePath != widget.book.linkedPdfFilePath;
    if (sourceChanged) {
      _pageChangeDebounce?.cancel();
      _displayedPageIndex = widget.pageIndex;
      _lastExpensiveLoadAt = _isExpensiveSource ? DateTime.now() : null;
      _loadPage(_displayedPageIndex);
      return;
    }
    if (oldWidget.pageIndex != widget.pageIndex) {
      if (_isExpensiveSource) {
        _scheduleExpensivePageChange();
      } else {
        _displayPage(widget.pageIndex);
      }
    }
  }

  void _scheduleExpensivePageChange() {
    // Throttle expensive archive/PDF preview generation instead of trailing
    // debounce: a continuously moving thumb still receives fresh previews.
    if (_pageChangeDebounce != null) return;
    final elapsed = _lastExpensiveLoadAt == null
        ? const Duration(milliseconds: 180)
        : DateTime.now().difference(_lastExpensiveLoadAt!);
    final delay = const Duration(milliseconds: 180) - elapsed;
    _pageChangeDebounce = Timer(delay.isNegative ? Duration.zero : delay, () {
      _pageChangeDebounce = null;
      if (!mounted) return;
      _lastExpensiveLoadAt = DateTime.now();
      _displayPage(widget.pageIndex);
    });
  }

  void _displayPage(int pageIndex) {
    if (!mounted) return;
    setState(() {
      _displayedPageIndex = pageIndex;
      _loadPage(pageIndex);
    });
  }

  @override
  void dispose() {
    _pageChangeDebounce?.cancel();
    super.dispose();
  }

  void _loadPage(int pageIndex) {
    final archivePath = widget.book.linkedArchiveFilePath;
    final pdfPath = widget.book.linkedPdfFilePath;
    if (archivePath == null ||
        pageIndex < 0 ||
        pageIndex >= widget.book.pages.length) {
      _archiveBytes = null;
    } else {
      _archiveBytes = CbzParser.readImageEntryBytesInBackground(
        archivePath,
        widget.book.pages[pageIndex].imageFileName,
        maxBytes: 128 * 1024 * 1024,
      );
    }
    if (pdfPath == null ||
        pageIndex < 0 ||
        pageIndex >= widget.book.pages.length) {
      _pdfBytes = null;
    } else {
      final page = widget.book.pages[pageIndex];
      _pdfBytes = LinkedPdfPageSource.render(
        pdfPath,
        page.sourcePageIndex ?? pageIndex,
        widthPx: 320,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final pages = widget.book.pages;
    final pageIndex = _displayedPageIndex;
    if (pageIndex < 0 || pageIndex >= pages.length) {
      return const _SeekPreviewPlaceholder();
    }
    final page = pages[pageIndex];
    final pdfPath = widget.book.linkedPdfFilePath;
    if (pdfPath != null) {
      final future = _pdfBytes;
      if (future == null) return const _SeekPreviewPlaceholder();
      return FutureBuilder<Uint8List>(
        key: ValueKey('pdf:$pageIndex'),
        future: future,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const _SeekPreviewLoading();
          }
          final bytes = snapshot.data;
          if (bytes == null) return const _SeekPreviewPlaceholder();
          return Image.memory(
            bytes,
            cacheWidth: 208,
            fit: BoxFit.contain,
            errorBuilder: (_, _, _) => const _SeekPreviewPlaceholder(),
          );
        },
      );
    }

    final safRelativePath = widget.book.safImagePathFor(page);
    final treeUri = widget.book.safTreeUri;
    if (treeUri != null && safRelativePath != null) {
      return Image(
        key: ValueKey('saf:$treeUri:$safRelativePath'),
        image: ResizeImage(
          AndroidSafImageProvider(
            treeUri: treeUri,
            relativePath: safRelativePath,
          ),
          width: 208,
        ),
        fit: BoxFit.contain,
        errorBuilder: (_, _, _) => const _SeekPreviewPlaceholder(),
      );
    }

    if (widget.book.linkedArchiveFilePath != null) {
      final future = _archiveBytes;
      if (future == null) return const _SeekPreviewPlaceholder();
      return FutureBuilder<Uint8List?>(
        key: ValueKey('archive:$pageIndex'),
        future: future,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const _SeekPreviewLoading();
          }
          final bytes = snapshot.data;
          if (bytes == null) return const _SeekPreviewPlaceholder();
          return Image.memory(
            bytes,
            cacheWidth: 208,
            fit: BoxFit.contain,
            errorBuilder: (_, _, _) => const _SeekPreviewPlaceholder(),
          );
        },
      );
    }

    return Image(
      key: ValueKey('file:$pageIndex:${page.imageFileName}'),
      image: fileImage(
        File('${widget.book.imageDirPath}/${page.imageFileName}'),
        cacheWidth: 208,
      ),
      fit: BoxFit.contain,
      errorBuilder: (_, _, _) => const _SeekPreviewPlaceholder(),
    );
  }
}

class _SeekPreviewPlaceholder extends StatelessWidget {
  const _SeekPreviewPlaceholder();

  @override
  Widget build(BuildContext context) => const ColoredBox(
    color: Color(0xff202020),
    child: Center(child: Icon(Icons.photo_outlined, color: Colors.white54)),
  );
}

class _SeekPreviewLoading extends StatelessWidget {
  const _SeekPreviewLoading();

  @override
  Widget build(BuildContext context) => const ColoredBox(
    color: Color(0xff202020),
    child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
  );
}
