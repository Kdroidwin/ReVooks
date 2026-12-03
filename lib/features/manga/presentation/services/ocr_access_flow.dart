import 'package:flutter/material.dart';
import 'package:mekuru/core/services/secret_store.dart';
import 'package:mekuru/features/settings/data/services/ocr_server_config.dart'
    as ocr_server_config;
import 'package:mekuru/features/settings/presentation/screens/reading_settings_screen.dart';
import 'package:mekuru/l10n/generated/app_localizations.dart';
import 'package:mekuru/l10n/l10n.dart';
import 'package:mekuru/shared/utils/app_routes.dart';

/// Setup flow for an optional user-hosted OCR server. No account, purchase,
/// or vendor service is required for on-device OCR.
class OcrAccessFlow {
  OcrAccessFlow({
    SecretStore? ocrAuthSecretStorage,
    Future<String?> Function()? loadCustomServerBearerKey,
    Future<void> Function(BuildContext context)? openSettingsScreen,
  }) : _ocrAuthSecretStorage =
           ocrAuthSecretStorage ?? ocr_server_config.ocrCustomServerSecretStore,
       _loadCustomServerBearerKeyOverride = loadCustomServerBearerKey,
       _openSettingsScreenOverride = openSettingsScreen;

  static OcrAccessFlow instance = OcrAccessFlow();

  final SecretStore _ocrAuthSecretStorage;
  final Future<String?> Function()? _loadCustomServerBearerKeyOverride;
  final Future<void> Function(BuildContext context)?
  _openSettingsScreenOverride;

  Future<bool> ensureRemoteServerReady(
    BuildContext context, {
    required String Function() getServerUrl,
  }) async {
    while (true) {
      if (!context.mounted) return false;
      final serverUrl = getServerUrl().trim();
      if (ocr_server_config.isUnsetOrBuiltInOcrServerUrl(serverUrl)) {
        final action = await _showSetupDialog(
          context,
          title: (l) => l.ocrCustomServerRequiredTitle,
          body: (l) => l.ocrCustomServerRequiredBody,
        );
        if (action != _SetupDialogAction.openSettings) return false;
        if (!context.mounted) return false;
        await _openSettingsScreen(context);
        continue;
      }

      final bearerKey = await _loadCustomServerBearerKey();
      if (bearerKey == null || bearerKey.trim().isEmpty) {
        final action = await _showSetupDialog(
          context,
          title: (l) => l.ocrCustomServerKeyRequiredTitle,
          body: (l) => l.ocrCustomServerKeyRequiredBody,
        );
        if (action != _SetupDialogAction.openSettings) return false;
        if (!context.mounted) return false;
        await _openSettingsScreen(context);
        continue;
      }
      return true;
    }
  }

  Future<String?> _loadCustomServerBearerKey() =>
      _loadCustomServerBearerKeyOverride?.call() ??
      _ocrAuthSecretStorage.load();

  Future<void> _openSettingsScreen(BuildContext context) {
    if (_openSettingsScreenOverride != null) {
      return _openSettingsScreenOverride!(context);
    }
    return Navigator.of(context).push(
      namedRoute('reading_settings', (_) => const ReadingSettingsScreen()),
    );
  }

  Future<_SetupDialogAction?> _showSetupDialog(
    BuildContext context, {
    required String Function(AppLocalizations localization) title,
    required String Function(AppLocalizations localization) body,
  }) {
    return showDialog<_SetupDialogAction>(
      context: context,
      builder: (dialogContext) {
        final localization = dialogContext.l10n;
        return AlertDialog(
          title: Text(title(localization)),
          content: Text(body(localization)),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(
                dialogContext,
              ).pop(_SetupDialogAction.cancel),
              child: Text(localization.commonCancel),
            ),
            FilledButton(
              onPressed: () => Navigator.of(
                dialogContext,
              ).pop(_SetupDialogAction.openSettings),
              child: Text(localization.commonOpenSettings),
            ),
          ],
        );
      },
    );
  }
}

enum _SetupDialogAction { cancel, openSettings }
