import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

/// Metadata extracted from an EPUB file.
class EpubMetadata {
  final String title;
  final String? author;
  final String? coverImageRelativePath;
  final String? language;
  final String? pageProgressionDirection;

  /// The `primary-writing-mode` from OPF metadata (e.g. `vertical-rl`,
  /// `horizontal-tb`). Used to determine whether content is vertical text
  /// independently of page-progression-direction.
  final String? primaryWritingMode;

  /// Whether any stylesheet or content document declares a vertical
  /// `writing-mode`. Fallback vertical-text signal for EPUBs whose OPF
  /// lacks `primary-writing-mode` (true vertical books always declare
  /// `writing-mode: vertical-rl` in CSS).
  final bool hasVerticalCss;

  const EpubMetadata({
    required this.title,
    this.author,
    this.coverImageRelativePath,
    this.language,
    this.pageProgressionDirection,
    this.primaryWritingMode,
    required this.hasVerticalCss,
  });
}

/// Maximum EPUB import size. The bound is the reader, not import (which
/// works entry-at-a-time): the WebView JS heap must hold the whole file
/// (`_epubBuf` in reader_bridge.js) plus epub.js's parsed book.
const _maxEpubBytes = 400 * 1024 * 1024;

/// The EPUB reader loads the source file into its WebView heap and the import
/// path also writes extracted members to disk. Larger expanded archives are
/// not usable on supported devices and can exhaust storage or memory.
const _maxExpandedEpubBytes = 1024 * 1024 * 1024;

/// Files above this trigger the low-memory import warning: the old import
/// cap, below which months of installs produced no reader OOM reports.
const largeEpubWarnBytes = 200 * 1024 * 1024;

/// Total-RAM floor for that warning — the reader holds the whole file in the
/// WebView JS heap, so low-RAM devices are the likely first casualty.
const lowRamDeviceThresholdMb = 4096;

/// Matches a vertical `writing-mode` CSS declaration, including the
/// `-epub-`/`-webkit-` vendor prefixes and the legacy `tb-rl`/`tb-lr` values.
final _verticalWritingModeCss = RegExp(
  r'writing-mode\s*:\s*(?:vertical|tb-rl|tb-lr)',
  caseSensitive: false,
);

const _stylesheetExtension = '.css';

/// Content documents can carry the declaration in inline styles or
/// `<style>` blocks.
const _contentDocExtensions = {'.xhtml', '.html', '.htm'};

bool _declaresVerticalWritingMode(List<int> bytes) =>
    _verticalWritingModeCss.hasMatch(utf8.decode(bytes, allowMalformed: true));

/// Resolves an EPUB-internal href [ref] against [baseDir] (both root-relative
/// POSIX paths inside the EPUB), returning null for refs that are unusable —
/// empty, scheme'd (http:, data:), or carrying malformed percent-escapes —
/// or that escape the EPUB root.
String? resolveEpubHref(String baseDir, String ref) {
  final bare = ref.split('#').first.split('?').first;
  if (bare.isEmpty || bare.startsWith('data:')) return null;
  if (Uri.tryParse(bare)?.hasScheme ?? false) return null;
  final String decoded;
  try {
    decoded = Uri.decodeFull(bare);
  } on ArgumentError {
    return null;
  }
  final safeRef = decoded.replaceAll('\\', '/');
  final safeBase = baseDir.replaceAll('\\', '/');
  if (safeRef.startsWith('/') ||
      RegExp(r'^[a-zA-Z]:').hasMatch(safeRef) ||
      safeRef.contains('\u0000')) {
    return null;
  }
  final normalizedBase = p.posix.normalize(safeBase);
  if (normalizedBase == '..' ||
      normalizedBase.startsWith('../') ||
      normalizedBase.startsWith('/')) {
    return null;
  }
  final resolved = p.posix.normalize(
    p.posix.join(normalizedBase == '.' ? '' : normalizedBase, safeRef),
  );
  if (resolved == '..' ||
      resolved.startsWith('../') ||
      resolved.startsWith('/') ||
      RegExp(r'^[a-zA-Z]:').hasMatch(resolved)) {
    return null;
  }
  return resolved;
}

/// Returns a safe, archive-root-relative path for an untrusted ZIP member.
/// ZIP names use `/` on every platform, but some creators encode traversal
/// with Windows separators; normalize those before checking containment.
String? _safeArchiveEntryPath(String entryName) {
  final normalizedSeparators = entryName.replaceAll('\\', '/');
  if (normalizedSeparators.isEmpty ||
      normalizedSeparators.startsWith('/') ||
      RegExp(r'^[a-zA-Z]:').hasMatch(normalizedSeparators) ||
      normalizedSeparators.contains('\u0000')) {
    return null;
  }
  final normalized = p.posix.normalize(normalizedSeparators);
  if (normalized == '.' ||
      normalized == '..' ||
      normalized.startsWith('../') ||
      normalized.startsWith('/') ||
      RegExp(r'^[a-zA-Z]:').hasMatch(normalized)) {
    return null;
  }
  return normalized;
}

/// Parses EPUB files to extract metadata and cover images.
class EpubParser {
  /// Title used when the EPUB metadata has no usable title: the file's own
  /// name, which is far more recognizable in the library than a generic
  /// "Unknown Title".
  static String _fallbackTitleFor(String epubPath) =>
      p.basenameWithoutExtension(epubPath);

  /// Throws when [file] exceeds the import size cap.
  ///
  /// Public so import can reject the source file *before* copying it into
  /// app storage — a rejected import must not strand a full-size copy.
  static Future<void> ensureWithinSizeCap(File file) async {
    final fileSize = await file.length();
    if (fileSize > _maxEpubBytes) {
      // ceil() so a barely-over file never reads back as equal to the cap.
      throw FileSystemException(
        'EPUB file is too large (${(fileSize / 1024 / 1024).ceil()} MB). '
        'Maximum supported size is ${_maxEpubBytes ~/ 1024 ~/ 1024} MB.',
        file.path,
      );
    }
  }

  /// archive throws ArgumentError/RangeError on some corrupt streams and
  /// FormatException on bad signatures; surface either as a clean
  /// "corrupt EPUB" rather than a raw RangeError to the import flow.
  /// Non-zip and truncated input does not throw: it decodes to an empty
  /// archive, which [parseEpub] refuses.
  static Archive _decodeOrThrow(InputFileStream input, String epubPath) {
    late final Archive archive;
    try {
      archive = ZipDecoder().decodeStream(input);
    } catch (e) {
      throw FileSystemException(
        'EPUB file is corrupt or not a valid archive',
        epubPath,
      );
    }
    var expandedBytes = 0;
    for (final entry in archive.files) {
      if (!entry.isFile) continue;
      if (entry.size < 0 ||
          entry.size > _maxExpandedEpubBytes - expandedBytes) {
        throw FileSystemException(
          'EPUB expands beyond the supported size limit',
          epubPath,
        );
      }
      expandedBytes += entry.size;
    }
    return archive;
  }

  /// Parse an EPUB file and extract its metadata + cover image.
  ///
  /// [epubPath] is the path to the .epub file.
  /// [extractDir] is where the EPUB contents will be unzipped.
  /// Returns [EpubMetadata] with title, author, and cover path.
  /// Throws a [FormatException] when the archive has no container.xml or
  /// package document.
  static Future<EpubMetadata> parseEpub(
    String epubPath,
    String extractDir,
  ) async {
    final file = File(epubPath);
    if (!await file.exists()) {
      throw FileSystemException('EPUB file not found', epubPath);
    }
    await ensureWithinSizeCap(file);

    // Stream-decode the EPUB ZIP to avoid loading the entire file into memory.
    var hasVerticalCss = false;
    final input = InputFileStream(epubPath);
    try {
      final archive = _decodeOrThrow(input, epubPath);

      hasVerticalCss = _sniffVerticalCss(archive);

      // Extract entry-by-entry, clearing each one — ArchiveFile.content
      // caches decompressed bytes forever, so without clear() the whole
      // decompressed EPUB accumulates in the Dart heap.
      final extractionRoot = p.normalize(p.absolute(extractDir));
      await Directory(extractionRoot).create(recursive: true);
      for (final entry in archive.files) {
        if (!entry.isFile) continue;
        final safeName = _safeArchiveEntryPath(entry.name);
        if (safeName == null) continue;
        final outPath = p.normalize(
          p.absolute(p.join(extractionRoot, safeName)),
        );
        if (!p.isWithin(extractionRoot, outPath)) continue;
        final outFile = File(outPath);
        if (!await _createSafeParentDirectories(
          extractionRoot,
          outFile.parent,
        )) {
          continue;
        }
        if (await FileSystemEntity.type(outFile.path, followLinks: false) ==
            FileSystemEntityType.link) {
          continue;
        }
        await outFile.writeAsBytes(entry.content as List<int>);
        // clear(), never close(): every entry shares the InputFileStream's
        // single file handle — closing one empties all later entries.
        entry.clear();
      }
    } finally {
      input.close();
    }

    // 1. Parse META-INF/container.xml to find the OPF file path. Without
    // it the book would import empty and never open (epub.js starts from
    // it); non-zip and truncated files end up here too, as empty archives.
    final opfPath = await findOpfPath(extractDir);
    if (opfPath == null) {
      throw const FormatException(
        'EPUB has no META-INF/container.xml rootfile',
      );
    }

    // 2. Parse the OPF file for title, author, cover
    return _parseOpf(
      extractDir,
      opfPath,
      fallbackTitle: _fallbackTitleFor(epubPath),
      hasVerticalCss: hasVerticalCss,
    );
  }

  /// Parse only metadata from an EPUB without full extraction.
  /// Useful for previewing before committing to import.
  static Future<EpubMetadata> parseMetadataOnly(
    String epubPath, {
    bool inspectVerticalWritingMode = true,
  }) async {
    final file = File(epubPath);
    if (!await file.exists()) {
      throw FileSystemException('EPUB file not found', epubPath);
    }
    await ensureWithinSizeCap(file);

    // Stream-decode the archive: the OPF metadata needs only 2 small XML
    // files; the vertical-CSS sniff additionally inflates stylesheet and
    // content entries (CSS first, so vertical books stop early).
    final fallbackTitle = _fallbackTitleFor(epubPath);
    final input = InputFileStream(epubPath);
    try {
      final archive = _decodeOrThrow(input, epubPath);

      // Thumbnail callers only need OPF metadata. Scanning every chapter to
      // detect vertical CSS can make a cover preview take as long as opening
      // the whole book, especially for large EPUB novels.
      final hasVerticalCss = inspectVerticalWritingMode
          ? _sniffVerticalCss(archive)
          : false;
      EpubMetadata fallback() =>
          EpubMetadata(title: fallbackTitle, hasVerticalCss: hasVerticalCss);

      // Find container.xml in the archive
      final containerFile = archive.findFile('META-INF/container.xml');
      if (containerFile == null) {
        return fallback();
      }

      final containerXml = XmlDocument.parse(
        utf8.decode(containerFile.content as List<int>),
      );
      final opfPath = extractOpfPathFromXml(containerXml);
      if (opfPath == null) {
        return fallback();
      }

      // Find the OPF file in the archive
      final opfFile = archive.findFile(opfPath);
      if (opfFile == null) {
        return fallback();
      }

      final opfXml = XmlDocument.parse(
        utf8.decode(opfFile.content as List<int>),
      );
      final opfDir = p.dirname(opfPath);

      return _extractMetadataFromOpf(
        opfXml,
        opfDir,
        fallbackTitle: fallbackTitle,
        hasVerticalCss: hasVerticalCss,
      );
    } finally {
      input.close();
    }
  }

  /// Reads just the cover asset named by parsed EPUB metadata. Linked books
  /// cache this single image for the library grid while leaving the EPUB and
  /// its chapters in the user's selected folder.
  static Future<List<int>?> extractCoverImageBytes(
    String epubPath,
    String coverImageRelativePath, {
    int maxBytes = 16 * 1024 * 1024,
  }) async {
    var entryPath = coverImageRelativePath.replaceAll('\\', '/');
    try {
      entryPath = Uri.decodeFull(entryPath);
    } on ArgumentError {
      return null;
    }
    entryPath = p.posix.normalize(entryPath);
    if (entryPath.isEmpty ||
        entryPath.startsWith('/') ||
        entryPath == '..' ||
        entryPath.startsWith('../')) {
      return null;
    }

    final input = InputFileStream(epubPath);
    try {
      final entry = _decodeOrThrow(input, epubPath).findFile(entryPath);
      if (entry == null || !entry.isFile || entry.size > maxBytes) {
        return null;
      }
      final bytes = List<int>.from(entry.content as List<int>);
      entry.clear();
      return bytes;
    } finally {
      input.close();
    }
  }

  /// Whether any stylesheet or content document in [archive] declares a
  /// vertical writing-mode.
  ///
  /// Stylesheets nearly always carry the declaration and are tiny next to
  /// content documents, so they are scanned first — vertical books
  /// short-circuit before every chapter is inflated.
  static bool _sniffVerticalCss(Archive archive) =>
      _anyEntryDeclaresVertical(
        archive,
        (ext) => ext == _stylesheetExtension,
      ) ||
      _anyEntryDeclaresVertical(archive, _contentDocExtensions.contains);

  static bool _anyEntryDeclaresVertical(
    Archive archive,
    bool Function(String extension) wanted,
  ) {
    for (final entry in archive.files) {
      if (!entry.isFile) continue;
      final safeName = _safeArchiveEntryPath(entry.name);
      if (safeName == null || !wanted(p.extension(safeName).toLowerCase())) {
        continue;
      }
      // Writing-mode declarations live in small stylesheets or markup. Do
      // not inflate an unusually large content member just to sniff it.
      final sniffLimit =
          p.extension(safeName).toLowerCase() == _stylesheetExtension
          ? 4 * 1024 * 1024
          : 32 * 1024 * 1024;
      if (entry.size > sniffLimit) continue;
      // rawContent.getStream() inflates without caching — `.content` would
      // pin every sniffed chapter in memory at once for horizontal books.
      final raw = entry.rawContent;
      if (raw != null &&
          _declaresVerticalWritingMode(raw.getStream().toUint8List())) {
        return true;
      }
    }
    return false;
  }

  /// Find the OPF file path from META-INF/container.xml.
  static Future<String?> findOpfPath(String extractDir) async {
    final containerPath = p.join(extractDir, 'META-INF', 'container.xml');
    final containerFile = File(containerPath);
    if (!await containerFile.exists()) return null;

    final containerXml = XmlDocument.parse(await containerFile.readAsString());
    return extractOpfPathFromXml(containerXml);
  }

  /// Extract the OPF path from a parsed container.xml document.
  static String? extractOpfPathFromXml(XmlDocument containerXml) {
    // <rootfile full-path="OEBPS/content.opf" .../>
    final rootfiles = containerXml.findAllElements('rootfile');
    if (rootfiles.isEmpty) return null;

    final fullPath = rootfiles.first.getAttribute('full-path');
    return fullPath == null ? null : resolveEpubHref('', fullPath);
  }

  /// Parse the OPF file for metadata and cover image path.
  static Future<EpubMetadata> _parseOpf(
    String extractDir,
    String opfPath, {
    required String fallbackTitle,
    required bool hasVerticalCss,
  }) async {
    final safeOpfPath = resolveEpubHref('', opfPath);
    if (safeOpfPath == null) {
      throw const FormatException('EPUB package document path is invalid');
    }
    final opfFile = File(p.join(extractDir, safeOpfPath));
    if (!await opfFile.exists()) {
      throw const FormatException('EPUB package document is missing');
    }

    final opfXml = XmlDocument.parse(await opfFile.readAsString());
    final opfDir = p.posix.dirname(safeOpfPath);

    return _extractMetadataFromOpf(
      opfXml,
      opfDir,
      fallbackTitle: fallbackTitle,
      hasVerticalCss: hasVerticalCss,
    );
  }

  /// Extract metadata from a parsed OPF XML document.
  static EpubMetadata _extractMetadataFromOpf(
    XmlDocument opfXml,
    String opfDir, {
    required String fallbackTitle,
    required bool hasVerticalCss,
  }) {
    // Extract title from <dc:title>, falling back to <title> without the
    // namespace prefix, then to the EPUB's own filename.
    String? title;
    for (final tag in const ['dc:title', 'title']) {
      final elements = opfXml.findAllElements(tag);
      if (elements.isEmpty) continue;
      final t = elements.first.innerText.trim();
      if (t.isNotEmpty) {
        title = t;
        break;
      }
    }

    // Extract author from <dc:creator>
    String? author;
    final creatorElements = opfXml.findAllElements('dc:creator');
    if (creatorElements.isNotEmpty) {
      author = creatorElements.first.innerText.trim();
    }
    if (author == null) {
      final creatorElements2 = opfXml.findAllElements('creator');
      if (creatorElements2.isNotEmpty) {
        author = creatorElements2.first.innerText.trim();
      }
    }

    // Extract cover image path
    String? coverRelativePath;
    String? resolveManifestHref(String href) => resolveEpubHref(opfDir, href);

    // Strategy 1: Look for <meta name="cover" content="cover-image-id"/>
    final metaElements = opfXml.findAllElements('meta');
    String? coverId;
    for (final meta in metaElements) {
      if (meta.getAttribute('name') == 'cover') {
        coverId = meta.getAttribute('content');
        break;
      }
    }

    // Strategy 2: Look for <item> with id matching coverId or properties="cover-image"
    final manifestItems = opfXml.findAllElements('item');
    for (final item in manifestItems) {
      final itemId = item.getAttribute('id');
      final properties = item.getAttribute('properties') ?? '';
      final href = item.getAttribute('href');

      if (href == null) continue;

      // Match by cover id from meta
      if (coverId != null && itemId == coverId) {
        coverRelativePath = resolveManifestHref(href);
        if (coverRelativePath == null) continue;
        break;
      }

      // Match by properties="cover-image" (EPUB 3)
      if (properties.contains('cover-image')) {
        coverRelativePath = resolveManifestHref(href);
        if (coverRelativePath == null) continue;
        break;
      }
    }

    // Strategy 3: Look for item with id containing "cover" and image media type
    if (coverRelativePath == null) {
      for (final item in manifestItems) {
        final itemId = item.getAttribute('id')?.toLowerCase() ?? '';
        final mediaType = item.getAttribute('media-type') ?? '';
        final href = item.getAttribute('href');

        if (href != null &&
            itemId.contains('cover') &&
            mediaType.startsWith('image/')) {
          coverRelativePath = resolveManifestHref(href);
          if (coverRelativePath == null) continue;
          break;
        }
      }
    }

    // Some older EPUB 2 files omit the cover meta entry and use a generic
    // image id. Fall back to their first manifest image so linked books still
    // get a usable cover preview.
    if (coverRelativePath == null) {
      for (final item in manifestItems) {
        final mediaType = item.getAttribute('media-type') ?? '';
        final href = item.getAttribute('href');
        if (href != null && mediaType.startsWith('image/')) {
          coverRelativePath = resolveManifestHref(href);
          if (coverRelativePath == null) continue;
          break;
        }
      }
    }

    // Extract language from <dc:language>
    String? language;
    final langElements = opfXml.findAllElements('dc:language');
    if (langElements.isNotEmpty) {
      language = langElements.first.innerText.trim().toLowerCase();
    }
    // Fallback: try without namespace prefix
    if (language == null) {
      final langElements2 = opfXml.findAllElements('language');
      if (langElements2.isNotEmpty) {
        language = langElements2.first.innerText.trim().toLowerCase();
      }
    }
    // Normalize to primary subtag only (e.g., "en-US" → "en")
    if (language != null && language.contains('-')) {
      language = language.split('-').first;
    }

    // Extract page-progression-direction from <spine>
    String? pageProgressionDirection;
    final spineElements = opfXml.findAllElements('spine');
    if (spineElements.isNotEmpty) {
      pageProgressionDirection = spineElements.first.getAttribute(
        'page-progression-direction',
      );
    }

    // Extract primary-writing-mode from <meta name="primary-writing-mode">
    String? primaryWritingMode;
    for (final meta in metaElements) {
      if (meta.getAttribute('name') == 'primary-writing-mode') {
        primaryWritingMode = meta.getAttribute('content')?.toLowerCase();
        break;
      }
    }

    return EpubMetadata(
      title: title ?? fallbackTitle,
      author: author,
      coverImageRelativePath: coverRelativePath,
      language: language,
      pageProgressionDirection: pageProgressionDirection,
      primaryWritingMode: primaryWritingMode,
      hasVerticalCss: hasVerticalCss,
    );
  }

  /// Creates parent directories while refusing symlinks and non-directory
  /// path components. This protects reused extraction directories in addition
  /// to the lexical archive-member containment checks.
  static Future<bool> _createSafeParentDirectories(
    String root,
    Directory parent,
  ) async {
    final parentPath = p.normalize(p.absolute(parent.path));
    if (parentPath != root && !p.isWithin(root, parentPath)) return false;
    final relative = p.relative(parentPath, from: root);
    if (relative == '.') return true;

    var current = root;
    for (final component in p.split(relative)) {
      current = p.join(current, component);
      final type = await FileSystemEntity.type(current, followLinks: false);
      if (type == FileSystemEntityType.link) return false;
      if (type == FileSystemEntityType.notFound) {
        await Directory(current).create();
      } else if (type != FileSystemEntityType.directory) {
        return false;
      }
    }
    return true;
  }
}
