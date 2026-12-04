import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../data/models/reader_settings.dart';

/// Serializes orientation updates so a slow platform-channel call from a
/// previous selection cannot override the most recent setting or route exit.
class ReaderOrientationLock {
  ReaderOrientationLock._();

  static Future<void> _pending = Future<void>.value();

  static Future<void> apply(ReaderOrientation orientation) {
    final target = switch (orientation) {
      ReaderOrientation.system => const <DeviceOrientation>[],
      ReaderOrientation.portrait => const [
        DeviceOrientation.portraitUp,
        DeviceOrientation.portraitDown,
      ],
      ReaderOrientation.landscape => const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ],
    };

    _pending = _pending.catchError((_) {}).then((_) async {
      if (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS) {
        await SystemChrome.setPreferredOrientations(target);
      }
    });
    return _pending;
  }

  static Future<void> reset() => apply(ReaderOrientation.system);
}
