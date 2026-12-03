import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Size;

import 'package:image/image.dart' as img;
import 'package:mekuru/features/manga/data/services/pdf_text_blocks.dart';
import 'package:pdfrx/pdfrx.dart';

/// PDFium access shared by PDF import and linked PDF books.
class PdfPages {
  PdfPages._(this._document);

  final PdfDocument _document;
  static const _maxPixels = 4000000;

  static Future<PdfPages> open(String path) async {
    await pdfrxFlutterInitialize();
    return PdfPages._(await PdfDocument.openFile(path));
  }

  int get pageCount => _document.pages.length;

  ({int width, int height}) pageSize(int index, {required int widthPx}) {
    final page = _document.pages[index];
    final scale = _scaleFor(page, widthPx);
    return (
      width: math.max(1, (page.width * scale).round()),
      height: math.max(1, (page.height * scale).round()),
    );
  }

  /// Reads the PDF text layer and maps glyphs onto the image pixel grid,
  /// without rasterizing or writing a page image.
  Future<({int width, int height, List<PdfGlyph> glyphs})> describePage(
    int index, {
    required int widthPx,
  }) async {
    final size = pageSize(index, widthPx: widthPx);
    return (
      width: size.width,
      height: size.height,
      glyphs: await _readGlyphs(
        _document.pages[index],
        size.width,
        size.height,
      ),
    );
  }

  /// Renders one page to in-memory JPEG bytes for a linked PDF reader.
  Future<Uint8List> renderBytes(int index, {required int widthPx}) async {
    final page = _document.pages[index];
    final scale = _scaleFor(page, widthPx);
    final image = await page.render(
      fullWidth: page.width * scale,
      fullHeight: page.height * scale,
    );
    if (image == null) throw StateError('PDF page did not render');
    final pixels = TransferableTypedData.fromList([image.pixels]);
    final (width, height) = (image.width, image.height);
    image.dispose();
    return Isolate.run(() => _encodeJpeg(pixels, width, height));
  }

  /// Renders page [index] to [outPath] and returns its text layer.
  Future<({int width, int height, List<PdfGlyph> glyphs, Future<void> written})>
  render(int index, {required int widthPx, required String outPath}) async {
    final page = _document.pages[index];
    final scale = _scaleFor(page, widthPx);
    final image = await page.render(
      fullWidth: page.width * scale,
      fullHeight: page.height * scale,
    );
    if (image == null) throw StateError('PDF page did not render');
    final (width, height) = (image.width, image.height);
    final pixels = TransferableTypedData.fromList([image.pixels]);
    image.dispose();
    final written = Isolate.run(
      () => _writeJpeg(pixels, width, height, outPath),
    );
    final glyphs = await _readGlyphs(page, width, height);
    return (width: width, height: height, glyphs: glyphs, written: written);
  }

  double _scaleFor(PdfPage page, int widthPx) => math.min(
    widthPx / page.width,
    math.sqrt(_maxPixels / (page.width * page.height)),
  );

  Future<List<PdfGlyph>> _readGlyphs(
    PdfPage page,
    int width,
    int height,
  ) async {
    final text = await page.loadText();
    if (text == null) return const [];
    final size = Size(width.toDouble(), height.toDouble());
    final glyphs = <PdfGlyph>[];
    final count = math.min(text.charRects.length, text.fullText.length);
    for (var i = 0; i < count; i++) {
      final r = text.charRects[i].toRect(page: page, scaledPageSize: size);
      glyphs.add(PdfGlyph(text.fullText[i], r.left, r.top, r.right, r.bottom));
    }
    return glyphs;
  }

  Future<void> close() => _document.dispose();
}

/// A linked PDF document remains open for the reader route. Page rendering is
/// serialized because adjacent pages may request PDFium work concurrently.
class LinkedPdfPageSource {
  static final Map<String, _LinkedPdfSession> _sessions = {};

  static Future<void> acquire(String path) async {
    final session = _sessions.putIfAbsent(path, () => _LinkedPdfSession(path));
    session.references++;
    try {
      await session.opened;
    } catch (_) {
      if (identical(_sessions[path], session)) _sessions.remove(path);
      rethrow;
    }
  }

  static Future<Uint8List> render(
    String path,
    int pageIndex, {
    required int widthPx,
  }) {
    final session = _sessions[path];
    if (session == null) {
      throw StateError('The linked PDF is no longer open.');
    }
    return session.run((pdf) => pdf.renderBytes(pageIndex, widthPx: widthPx));
  }

  static Future<void> release(String path) async {
    final session = _sessions[path];
    if (session == null) return;
    session.references--;
    if (session.references > 0) return;
    _sessions.remove(path);
    await session.run((pdf) => pdf.close());
  }
}

class _LinkedPdfSession {
  _LinkedPdfSession(String path) : opened = PdfPages.open(path);

  final Future<PdfPages> opened;
  Future<void> _tail = Future<void>.value();
  int references = 0;

  Future<T> run<T>(Future<T> Function(PdfPages pdf) operation) {
    final result = _tail.then((_) async => operation(await opened));
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }
}

Future<void> _writeJpeg(
  TransferableTypedData pixels,
  int width,
  int height,
  String path,
) async => File(path).writeAsBytes(_encodeJpeg(pixels, width, height));

Uint8List _encodeJpeg(TransferableTypedData pixels, int width, int height) =>
    Uint8List.fromList(
      img.encodeJpg(
        img.Image.fromBytes(
          width: width,
          height: height,
          bytes: pixels.materialize(),
          numChannels: 4,
          order: img.ChannelOrder.bgra,
        ),
        quality: 85,
      ),
    );
