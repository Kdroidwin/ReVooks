import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:mekuru/features/free_books/data/services/aozora_epub_builder.dart'
    show decodeCp932;

/// Builds a small EPUB wrapper around a plain-text book so it can use the
/// existing reader without keeping a second copy beside the source file.
Uint8List buildPlainTextEpub({
  required String title,
  required List<int> sourceBytes,
}) {
  final text = decodePlainText(
    sourceBytes,
  ).replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final language = RegExp(r'[\u3040-\u30ff]').hasMatch(text) ? 'ja' : 'en';
  final lines = text.split('\n');
  final chunks = <List<String>>[];
  var current = <String>[];
  var currentChars = 0;
  for (final line in lines) {
    if (current.isNotEmpty && currentChars + line.length > 80_000) {
      chunks.add(current);
      current = <String>[];
      currentChars = 0;
    }
    current.add(line);
    currentChars += line.length;
  }
  if (current.isNotEmpty || chunks.isEmpty) chunks.add(current);

  final archive = Archive();
  archive.addFile(
    ArchiveFile.noCompress(
      'mimetype',
      _mimetype.length,
      utf8.encode(_mimetype),
    ),
  );
  _add(archive, 'META-INF/container.xml', _containerXml);
  _add(archive, 'OEBPS/style.css', _styleCss(isJapanese: language == 'ja'));
  _add(archive, 'OEBPS/nav.xhtml', _nav(title, chunks.length, language));
  for (var i = 0; i < chunks.length; i++) {
    final paragraphs = <String>[];
    final currentParagraph = <String>[];
    var hasParagraphGap = false;
    void flushParagraph() {
      if (currentParagraph.isEmpty) return;
      paragraphs.add(
        '<p>${currentParagraph.map(_escapeXml).join('<br/>')}</p>',
      );
      currentParagraph.clear();
    }

    for (final line in chunks[i]) {
      if (line.trim().isEmpty) {
        flushParagraph();
        if (paragraphs.isNotEmpty && !hasParagraphGap) {
          paragraphs.add('<p class="blank">&#160;</p>');
          hasParagraphGap = true;
        }
      } else {
        hasParagraphGap = false;
        currentParagraph.add(line);
      }
    }
    flushParagraph();
    final body = paragraphs.join('\n');
    _add(
      archive,
      'OEBPS/text/chapter-${i + 1}.xhtml',
      _chapter(title, body, language),
    );
  }
  _add(archive, 'OEBPS/content.opf', _package(title, chunks.length, language));
  return ZipEncoder().encodeBytes(archive);
}

String decodePlainText(List<int> bytes) {
  if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
    return _decodeUtf16(bytes.sublist(2), littleEndian: true);
  }
  if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
    return _decodeUtf16(bytes.sublist(2), littleEndian: false);
  }
  if (bytes.length >= 3 &&
      bytes[0] == 0xEF &&
      bytes[1] == 0xBB &&
      bytes[2] == 0xBF) {
    return utf8.decode(bytes.sublist(3), allowMalformed: true);
  }
  try {
    return utf8.decode(bytes);
  } on FormatException {
    return decodeCp932(bytes);
  }
}

String _decodeUtf16(List<int> bytes, {required bool littleEndian}) {
  final units = <int>[];
  for (var i = 0; i + 1 < bytes.length; i += 2) {
    units.add(
      littleEndian
          ? bytes[i] | (bytes[i + 1] << 8)
          : (bytes[i] << 8) | bytes[i + 1],
    );
  }
  return String.fromCharCodes(units);
}

void _add(Archive archive, String name, String content) {
  archive.addFile(ArchiveFile.bytes(name, utf8.encode(content)));
}

String _escapeXml(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;');

String _chapter(String title, String body, String language) =>
    '''<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="$language" lang="$language">
<head><title>${_escapeXml(title)}</title><link rel="stylesheet" type="text/css" href="../style.css"/></head>
<body><section epub:type="bodymatter"><h1>${_escapeXml(title)}</h1>
$body
</section></body></html>''';

String _nav(String title, int chapters, String language) =>
    '''<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="$language" lang="$language">
<head><title>${_escapeXml(title)}</title></head><body><nav epub:type="toc"><h1>目次</h1><ol>
${List.generate(chapters, (i) => '<li><a href="text/chapter-${i + 1}.xhtml">${_escapeXml(title)} ${i + 1}</a></li>').join('\n')}
</ol></nav></body></html>''';

String _package(String title, int chapters, String language) =>
    '''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="book-id" xml:lang="$language">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="book-id">urn:uuid:plain-text</dc:identifier><dc:title>${_escapeXml(title)}</dc:title><dc:language>$language</dc:language></metadata>
<manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/><item id="style" href="style.css" media-type="text/css"/>
${List.generate(chapters, (i) => '<item id="chapter-${i + 1}" href="text/chapter-${i + 1}.xhtml" media-type="application/xhtml+xml"/>').join('\n')}
</manifest><spine page-progression-direction="${language == 'ja' ? 'rtl' : 'ltr'}">${List.generate(chapters, (i) => '<itemref idref="chapter-${i + 1}"/>').join()}</spine></package>''';

const _mimetype = 'application/epub+zip';
const _containerXml = '''<?xml version="1.0" encoding="UTF-8"?>
<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>''';
String _styleCss({required bool isJapanese}) =>
    '''@charset "UTF-8";
html, body { margin: 0; padding: 0; line-height: 1.8; ${isJapanese ? 'writing-mode: vertical-rl; -epub-writing-mode: vertical-rl;' : ''} }
h1 { font-size: 1.2em; font-weight: normal; margin: 0; margin-block-end: 1em; }
p { margin: 0; margin-block-end: .75em; white-space: pre-wrap; }
p.blank { block-size: .25em; margin: 0; }''';
