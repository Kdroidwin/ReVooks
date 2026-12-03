import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/material.dart';
import 'package:mekuru/features/library/data/services/epub_parser.dart';
import 'package:mekuru/l10n/l10n.dart';

/// Warns on low-memory phones before importing a selected EPUB larger than
/// the reader's whole-file WebView limit. Returns false when the user cancels.
Future<bool> confirmLargeEpubImportOnLowRamDevice(
  BuildContext context,
  List<String> filePaths,
) async {
  var largestBytes = 0;
  for (final path in filePaths) {
    try {
      final length = await File(path).length();
      if (length > largestBytes) largestBytes = length;
    } catch (_) {
      // Let the import pipeline report unreadable files.
    }
  }
  if (largestBytes <= largeEpubWarnBytes || !await _isLowMemoryDevice()) {
    return true;
  }

  if (!context.mounted) return false;
  final proceed = await showDialog<bool>(
    context: context,
    builder:
        (dialogContext) => AlertDialog(
          title: Text(context.l10n.libraryLargeImportWarnTitle),
          content: Text(
            context.l10n.libraryLargeImportWarnBody(
              sizeMb: largestBytes ~/ (1024 * 1024),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(context.l10n.commonCancel),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(context.l10n.libraryLargeImportWarnAction),
            ),
          ],
        ),
  );
  return proceed == true;
}

Future<bool> _isLowMemoryDevice() async {
  try {
    if (Platform.isIOS) {
      final info = await DeviceInfoPlugin().iosInfo;
      return info.physicalRamSize < lowRamDeviceThresholdMb;
    }
    if (!Platform.isAndroid) return false;
    final info = await DeviceInfoPlugin().androidInfo;
    return info.isLowRamDevice ||
        info.physicalRamSize < lowRamDeviceThresholdMb;
  } catch (_) {
    return false;
  }
}
