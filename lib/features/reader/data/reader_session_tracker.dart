import 'dart:math' as math;

/// Accumulates per-session reading activity for the on-device reading stats.
/// No data leaves the device.
class ReaderSessionTracker {
  ReaderSessionTracker({required this.bookFormat, Stopwatch? stopwatch})
    : _stopwatch = stopwatch ?? Stopwatch() {
    _stopwatch.start();
  }

  /// 'epub' or 'manga'.
  final String bookFormat;

  final Stopwatch _stopwatch;

  int _pagesTurned = 0;
  int _lookups = 0;
  int _lookupHits = 0;
  int _wordsSaved = 0;
  int _settingsChanged = 0;
  int _charactersRead = 0;

  ({String key, int chars, int sinceMs})? _pendingPage;
  double _screenCarry = 0;

  static const int minReportableMs = 1000;
  static const int pageDwellMs = 3000;

  void recordPageTurn() => _pagesTurned++;

  /// In scroll mode each newly revealed screenful counts as a page read.
  void recordScreensScrolled(double screens) {
    if (screens <= 0) return;
    _screenCarry += screens;
    final whole = (_screenCarry + 1e-9).floor();
    _pagesTurned += whole;
    _screenCarry = math.max(0, _screenCarry - whole);
  }

  void recordLookup({required bool hit}) {
    _lookups++;
    if (hit) _lookupHits++;
  }

  void recordWordSaved() => _wordsSaved++;

  void recordSettingsChanged() => _settingsChanged++;

  /// Counts a displayed page after it has stayed on screen for [pageDwellMs].
  /// A null [pageKey] counts positive characters immediately.
  void recordCharactersRead(int count, {String? pageKey}) {
    final chars = count > 0 ? count : 0;
    if (pageKey == null) {
      _charactersRead += chars;
      return;
    }
    final pending = _pendingPage;
    if (pending != null && pageKey == pending.key) {
      if (pending.chars == 0) {
        _pendingPage = (
          key: pending.key,
          chars: chars,
          sinceMs: pending.sinceMs,
        );
      }
      return;
    }
    _commitPendingPage();
    _pendingPage = (
      key: pageKey,
      chars: chars,
      sinceMs: _stopwatch.elapsedMilliseconds,
    );
  }

  void _commitPendingPage() {
    final pending = _pendingPage;
    if (pending == null) return;
    if (_stopwatch.elapsedMilliseconds - pending.sinceMs >= pageDwellMs) {
      _charactersRead += pending.chars;
    }
    _pendingPage = null;
  }

  bool get _hasActivity =>
      _pagesTurned > 0 ||
      _lookups > 0 ||
      _wordsSaved > 0 ||
      _settingsChanged > 0 ||
      _charactersRead > 0;

  void resume() {
    if (!_stopwatch.isRunning) _stopwatch.start();
  }

  /// Returns an on-device stats row and resets this session slice.
  Map<String, Object>? takeSummary({required String endReason}) {
    _commitPendingPage();
    final durationMs = _stopwatch.elapsedMilliseconds;
    if (durationMs < minReportableMs && !_hasActivity) return null;

    final summary = <String, Object>{
      'duration_ms': durationMs,
      'pages_turned': _pagesTurned,
      'lookups': _lookups,
      'lookup_hits': _lookupHits,
      'words_saved': _wordsSaved,
      'settings_changed': _settingsChanged,
      'characters_read': _charactersRead,
      'book_format': bookFormat,
      'end_reason': endReason,
    };

    _stopwatch
      ..stop()
      ..reset();
    _pagesTurned = 0;
    _lookups = 0;
    _lookupHits = 0;
    _wordsSaved = 0;
    _settingsChanged = 0;
    _charactersRead = 0;

    return summary;
  }
}
