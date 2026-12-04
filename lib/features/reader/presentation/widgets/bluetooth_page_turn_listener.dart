import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../reader_interaction_logic.dart';

/// Connects Android Bluetooth media buttons to the active reader only.
///
/// The native MediaSession is activated only when the user's setting is on
/// and this widget is mounted in a reader route.
class BluetoothPageTurnListener extends StatefulWidget {
  const BluetoothPageTurnListener({
    super.key,
    required this.enabled,
    required this.onIntent,
    required this.child,
  });

  final bool enabled;
  final ValueChanged<ReaderNavigationIntent> onIntent;
  final Widget child;

  @override
  State<BluetoothPageTurnListener> createState() =>
      _BluetoothPageTurnListenerState();
}

class _BluetoothPageTurnListenerState extends State<BluetoothPageTurnListener> {
  static const _channel = MethodChannel('revooks/bluetooth_reader');

  @override
  void initState() {
    super.initState();
    _channel.setMethodCallHandler(_onNativeCall);
    _syncEnabled(widget.enabled);
  }

  @override
  void didUpdateWidget(covariant BluetoothPageTurnListener oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enabled != widget.enabled) {
      _syncEnabled(widget.enabled);
    }
  }

  Future<void> _syncEnabled(bool enabled) async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _channel.invokeMethod<void>('setEnabled', {'enabled': enabled});
    } on MissingPluginException {
      // Other platforms do not register the Android media session.
    } on PlatformException {
      // A missing Android media session should not interrupt reading.
    }
  }

  Future<void> _onNativeCall(MethodCall call) async {
    if (call.method != 'turnPage' || call.arguments is! String) return;
    switch (call.arguments as String) {
      case 'next':
        widget.onIntent(ReaderNavigationIntent.goForward);
        return;
      case 'previous':
        widget.onIntent(ReaderNavigationIntent.goBackward);
        return;
    }
  }

  @override
  void dispose() {
    _channel.setMethodCallHandler(null);
    _syncEnabled(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
