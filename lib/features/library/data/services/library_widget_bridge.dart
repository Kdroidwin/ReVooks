import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:mekuru/core/database/database_provider.dart';

/// Sends small library metadata snapshots to the Android home-screen widget.
/// Book files remain in their original locations; only titles and cover paths
/// cross the platform channel.
class LibraryWidgetBridge {
  static const _channel = MethodChannel('revooks/library_widget');
  static String? _lastSnapshot;

  static void update(List<Book> books) {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    final snapshot = jsonEncode([
      for (final book in books.take(4))
        {'title': book.title, 'cover': book.coverImagePath},
    ]);
    if (snapshot == _lastSnapshot) return;
    _lastSnapshot = snapshot;
    _channel
        .invokeMethod<void>('updateLibrary', {'books': jsonDecode(snapshot)})
        .catchError((Object _) {});
  }
}
