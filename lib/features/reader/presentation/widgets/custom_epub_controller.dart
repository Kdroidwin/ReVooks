import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../../data/models/epub_models.dart';
import 'bridge_transfer.dart';

/// Dart-side controller for the custom epub.js bridge.
///
/// Wraps [InAppWebViewController] and exposes typed methods for every
/// JS function in reader_bridge.js.
class CustomEpubController {
  InAppWebViewController? _webView;

  void attach(InAppWebViewController controller) {
    _webView = controller;
  }

  /// Evaluates raw JavaScript in the reader WebView and returns the result.
  /// Test-only escape hatch for integration tests that need to inspect
  /// epub.js internals (e.g. detected writing mode and pagination axis).
  @visibleForTesting
  Future<dynamic> debugEvaluateJavascript(String source) =>
      _evaluateJavascript(source);

  /// Test-only: crashes the WebView's renderer, standing in for Android
  /// killing it for memory. Android only: WKWebView has no such page.
  @visibleForTesting
  Future<void> debugCrashRenderer() async =>
      _webView?.loadUrl(urlRequest: URLRequest(url: WebUri('chrome://crash')));

  void detach([InAppWebViewController? controller]) {
    if (controller != null && !identical(_webView, controller)) {
      return;
    }
    _webView = null;
    _failPendingRequests(StateError('EPUB web view is no longer attached'));
  }

  // ── Navigation ──────────────────────────────────────────────────────

  Future<bool> next() async {
    try {
      final result = await _evaluateJavascript('next()');
      return result == true || result == 'true' || result == 1;
    } catch (error) {
      debugPrint('[EPUB_DART] next-page request failed: $error');
      return false;
    }
  }

  void prev() => _eval('previous()');

  void setPageTurnAnimation(String animation) {
    _eval('setReaderPageTurnAnimation(${jsonEncode(animation)})');
  }

  Future<List<({String href, int index, String? imageHref, bool pageLike})>>
  getVisibleImageRefs() async {
    final raw = await _evaluateJavascript('getVisibleImageRefs()');
    final value = raw is String ? jsonDecode(raw) : raw;
    if (value is! List) return const [];
    return [
      for (final item in value)
        if (item is Map &&
            item['href'] is String &&
            item['index'] is num &&
            (item['index'] as num) >= 0)
          (
            href: item['href'] as String,
            index: (item['index'] as num).toInt(),
            imageHref: item['imageHref'] is String
                ? item['imageHref'] as String
                : null,
            pageLike: item['pageLike'] == true,
          ),
    ];
  }

  Future<Uint8List?> takeSeekPreview() {
    final webView = _webView;
    if (webView == null) return Future.value(null);
    return webView.takeScreenshot(
      screenshotConfiguration: ScreenshotConfiguration(
        snapshotWidth: 240,
        compressFormat: CompressFormat.JPEG,
        quality: 64,
        afterScreenUpdates: true,
      ),
    );
  }

  /// Captures the currently rendered EPUB viewport for a temporary zoom
  /// overlay. The bytes stay in memory and are never written to disk.
  Future<Uint8List?> takePageZoomSnapshot() {
    final webView = _webView;
    if (webView == null) return Future.value(null);
    return webView.takeScreenshot(
      screenshotConfiguration: ScreenshotConfiguration(
        compressFormat: CompressFormat.JPEG,
        quality: 94,
        afterScreenUpdates: true,
      ),
    );
  }

  void display({required String cfi}) {
    final escaped = cfi.replaceAll('"', '\\"');
    _eval('toCfi("$escaped")');
  }

  void toProgressPercentage(double progress) {
    assert(progress >= 0.0 && progress <= 1.0);
    _eval('toProgress($progress)');
  }

  /// Seeks via spine index and displayed page. This bypasses sparse CFI
  /// location tables used by generated web-novel EPUBs.
  void toDisplayedProgress(double progress) {
    assert(progress >= 0.0 && progress <= 1.0);
    _eval('toDisplayedProgress($progress)');
  }

  // ── Current location ────────────────────────────────────────────────

  Completer<EpubLocation>? _locationCompleter;

  Future<EpubLocation> getCurrentLocation() {
    // If a previous request hasn't completed yet (e.g. fast back-to-back
    // direction-change rebuilds), supersede it rather than orphaning its
    // future — otherwise the original caller's `await` hangs forever.
    _supersedeCompleter(_locationCompleter, 'getCurrentLocation');
    final completer = Completer<EpubLocation>();
    _locationCompleter = completer;
    unawaited(_requestCurrentLocation());
    return completer.future;
  }

  void _supersedeCompleter(Completer<Object?>? completer, String label) {
    if (completer != null && !completer.isCompleted) {
      completer.completeError(
        StateError('$label superseded by a newer request'),
      );
    }
  }

  void completeCurrentLocation(Map<String, dynamic> data) {
    if (_locationCompleter != null && !_locationCompleter!.isCompleted) {
      _locationCompleter!.complete(EpubLocation.fromJson(data));
    }
    _locationCompleter = null;
  }

  // ── Chapters ────────────────────────────────────────────────────────

  Future<List<EpubChapter>> getChapters() async {
    final result = await _evaluateJavascript('getChapters()');
    return parseChapterList(result);
  }

  // ── Display settings ────────────────────────────────────────────────

  void setFontSize(double fontSize) {
    _eval('setFontSize("${fontSize.round()}")');
  }

  void updateTheme({Color? foregroundColor, Map<String, dynamic>? customCss}) {
    final fgHex = foregroundColor != null ? _colorToHex(foregroundColor) : '';
    final cssJson = customCss != null ? jsonEncode(customCss) : 'null';
    _eval('updateTheme("$fgHex", $cssJson)');
  }

  /// Sends [file] to the open book as CSS family [family] and registers it
  /// in the chapters on screen. False when the web view is gone or the
  /// file cannot be read.
  Future<bool> applyUserFont(File file, String family) async {
    Future<bool> run(String source) async {
      try {
        await _evaluateJavascript(source);
        return true;
      } on StateError {
        return false;
      }
    }

    try {
      if (!await sendUserFont(file, family, run)) return false;
    } on IOException {
      return false;
    }
    return run('applyUserFont()');
  }

  /// Drops the added font from the bridge (a built-in font was chosen).
  void clearUserFont() => _eval('clearUserFont()');

  void setMargins(int horizontal, int vertical) {
    _eval('setMargins($horizontal, $vertical)');
  }

  void setLineSpacing(double factor) {
    _eval('setReaderLineSpacing($factor)');
  }

  void setPageFormat({
    required bool enabled,
    required int charactersPerLine,
    required int linesPerPage,
    required int indentCharacters,
  }) {
    _eval(
      'setReaderPageFormat(${jsonEncode({'enabled': enabled, 'charactersPerLine': charactersPerLine, 'linesPerPage': linesPerPage, 'indentCharacters': indentCharacters})})',
    );
  }

  void setImageAdjustments(double contrast, double gamma) {
    _eval('setReaderImageAdjustments($contrast, $gamma)');
  }

  void setAutoScroll(bool enabled) {
    _eval('setReaderAutoScroll($enabled)');
  }

  void setBodyBackground(Color color) {
    final hex = _colorToHex(color);
    _eval('setBodyBackground("$hex")');
  }

  void setDisableLinks(bool disabled) {
    _eval('setDisableLinks($disabled)');
  }

  void setExpandEpubImages(bool enabled) {
    _eval('setExpandEpubImages($enabled)');
  }

  void setTwoPageSpread(bool enabled) {
    _eval('setTwoPageSpread($enabled)');
  }

  void setFuriganaMode(String mode) {
    _eval('setFuriganaMode(${jsonEncode(mode)})');
  }

  // ── Search ──────────────────────────────────────────────────────────

  /// Starts `searchBook` in the bridge (see there), whose results come back
  /// through `CustomEpubViewer.onSearchProgress` tagged with [id].
  void searchBook(int id, String query) {
    _eval('searchBook($id, ${jsonEncode(query)})');
  }

  /// Jumps to a search hit's range [cfi] and marks it for a moment. [text]
  /// is the matched text, which picks the range's reading while generated
  /// furigana is on the page (as for [addHighlight]).
  void showSearchHit(String cfi, String text) {
    _eval('showSearchHit(${jsonEncode(cfi)}, ${jsonEncode(text)})');
  }

  // ── Annotations ─────────────────────────────────────────────────────

  /// [text] is the highlight's saved text. While generated furigana is on
  /// the page it picks between the two ways a CFI may have been saved (see
  /// `EpubCFI.textRange()` in epub.js).
  void addHighlight({
    required String cfi,
    Color color = Colors.yellow,
    double opacity = 0.3,
    String text = '',
  }) {
    final hex = _colorToHex(color);
    _eval('addHighlight("$cfi", "$hex", "$opacity", ${jsonEncode(text)})');
  }

  void removeHighlight(String cfi) => _eval('removeHighlight("$cfi")');

  /// Each of [cfis] as the reader writes a CFI now, or null where it is not
  /// in the displayed section (see `normalizeCfis` in reader_bridge.js).
  Future<List<String?>> normalizeCfis(List<String> cfis) async {
    final raw = await _evaluateJavascript('normalizeCfis(${jsonEncode(cfis)})');
    final list = raw is String ? jsonDecode(raw) : raw;
    return [for (final cfi in list as List) cfi as String?];
  }

  /// The title of the chapter [cfi], a position in the displayed section,
  /// falls under (see [pickChapterTitle]); '' when there is none or the web
  /// view cannot tell.
  Future<String> chapterTitleAt(String cfi) async {
    try {
      return chapterTitleFromPlacement(
        await _evaluateJavascript('tocPlacement(${jsonEncode(cfi)})'),
      );
    } catch (error) {
      debugPrint('[EPUB_DART] chapterTitleAt failed: $error');
      return '';
    }
  }

  void addUnderline(String cfi) => _eval('addUnderline("$cfi")');

  void removeUnderline(String cfi) => _eval('removeUnderline("$cfi")');

  // ── Word highlighting ───────────────────────────────────────────────

  /// Highlight a word in the EPUB at the given block character offset.
  void highlightWord(int blockCharStart, int wordLength) {
    _eval('highlightWordInBlock($blockCharStart, $wordLength)');
  }

  /// Clear the current word highlight.
  void clearWordHighlight() => _eval('clearWordHighlight()');

  // ── Selection ───────────────────────────────────────────────────────

  void clearSelection() => _eval('clearSelection()');

  /// Expand the current word selection to the full sentence.
  void expandToSentence() => _eval('expandToSentence()');

  // ── Text extraction ─────────────────────────────────────────────────

  Completer<String>? _pageTextCompleter;

  Future<String> getCurrentPageText() {
    _supersedeCompleter(_pageTextCompleter, 'getCurrentPageText');
    final completer = Completer<String>();
    _pageTextCompleter = completer;
    unawaited(_requestCurrentPageText());
    return completer.future;
  }

  void completePageText(String text) {
    if (_pageTextCompleter != null && !_pageTextCompleter!.isCompleted) {
      _pageTextCompleter!.complete(text);
    }
    _pageTextCompleter = null;
  }

  // ── Helpers ─────────────────────────────────────────────────────────

  void _eval(String source) {
    unawaited(_safeEval(source));
  }

  Future<void> _requestCurrentLocation() async {
    try {
      await _evaluateJavascript('getCurrentLocation()');
    } catch (error, stackTrace) {
      final completer = _locationCompleter;
      _locationCompleter = null;
      if (completer != null && !completer.isCompleted) {
        completer.completeError(error, stackTrace);
      }
    }
  }

  Future<void> _requestCurrentPageText() async {
    try {
      await _evaluateJavascript('getCurrentPageText()');
    } catch (error, stackTrace) {
      final completer = _pageTextCompleter;
      _pageTextCompleter = null;
      if (completer != null && !completer.isCompleted) {
        completer.completeError(error, stackTrace);
      }
    }
  }

  Future<dynamic> _evaluateJavascript(String source) async {
    final webView = _webView;
    if (webView == null) {
      throw StateError('EPUB web view is not attached');
    }

    try {
      return await webView.evaluateJavascript(source: source);
    } on MissingPluginException catch (error, stackTrace) {
      debugPrint('[EPUB_DART] JS bridge unavailable: $error');
      if (identical(_webView, webView)) {
        _webView = null;
      }
      _failPendingRequests(
        StateError('EPUB web view is no longer attached'),
        stackTrace,
      );
      throw StateError('EPUB web view is no longer attached');
    }
  }

  Future<void> _safeEval(String source) async {
    try {
      await _evaluateJavascript(source);
    } catch (error) {
      debugPrint('[EPUB_DART] JS call ignored: $error');
    }
  }

  void _failPendingRequests(Object error, [StackTrace? stackTrace]) {
    final locationCompleter = _locationCompleter;
    _locationCompleter = null;
    if (locationCompleter != null && !locationCompleter.isCompleted) {
      locationCompleter.completeError(error, stackTrace);
    }

    final pageTextCompleter = _pageTextCompleter;
    _pageTextCompleter = null;
    if (pageTextCompleter != null && !pageTextCompleter.isCompleted) {
      pageTextCompleter.completeError(error, stackTrace);
    }
  }

  String _colorToHex(Color c) {
    final r = (c.r * 255.0).round().clamp(0, 255);
    final g = (c.g * 255.0).round().clamp(0, 255);
    final b = (c.b * 255.0).round().clamp(0, 255);
    return '#${r.toRadixString(16).padLeft(2, '0')}'
        '${g.toRadixString(16).padLeft(2, '0')}'
        '${b.toRadixString(16).padLeft(2, '0')}';
  }
}
