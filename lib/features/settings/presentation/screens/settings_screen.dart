import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mekuru/core/config/app_links.dart';
import 'package:mekuru/features/ankidroid/presentation/providers/ankidroid_providers.dart';
import 'package:mekuru/features/ankidroid/presentation/screens/ankidroid_settings_screen.dart';
import 'package:mekuru/features/dictionary/presentation/screens/dictionary_manager_screen.dart';
import 'package:mekuru/features/reader/data/services/gemma_translation.dart';
import 'package:mekuru/features/reader/data/services/sentence_translation.dart';
import 'package:mekuru/features/reader/presentation/providers/gemma_download_provider.dart';
import 'package:mekuru/features/reader/presentation/widgets/translation_memory_warning.dart';
import 'package:mekuru/features/settings/data/services/app_settings_storage.dart';
import 'package:mekuru/features/settings/presentation/providers/app_settings_providers.dart';
import 'package:mekuru/features/settings/presentation/screens/navigation_bar_settings_screen.dart';
import 'package:mekuru/features/settings/presentation/widgets/home_tab_ui.dart';
import 'package:mekuru/features/library/presentation/providers/library_providers.dart';
import 'package:mekuru/features/settings/presentation/widgets/low_ram_mode_prompts.dart';
import 'package:mekuru/features/settings/presentation/widgets/settings_search_delegate.dart';
import 'package:mekuru/features/sync/presentation/screens/server_settings_screen.dart';
import 'package:mekuru/features/wanikani/presentation/providers/wanikani_providers.dart';
import 'package:mekuru/features/wanikani/presentation/screens/wanikani_settings_screen.dart';
import 'package:mekuru/features/settings/presentation/screens/about_screen.dart';
import 'package:mekuru/features/backup/presentation/screens/backup_settings_screen.dart';
import 'package:mekuru/features/settings/presentation/screens/downloads_screen.dart';
import 'package:mekuru/features/settings/presentation/screens/feedback_screen.dart';
import 'package:mekuru/features/settings/presentation/screens/reading_settings_screen.dart';
import 'package:mekuru/l10n/generated/app_localizations.dart';
import 'package:mekuru/l10n/l10n.dart';
import 'package:mekuru/shared/theme/app_theme.dart';
import 'package:mekuru/shared/utils/haptics.dart';
import 'package:mekuru/shared/widgets/settings/settings_rows.dart';
import 'package:mekuru/shared/utils/app_routes.dart';
import 'package:url_launcher/url_launcher.dart';

/// General app settings screen.
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  static const _appIconChannel = MethodChannel('revooks/app_icon');

  final Map<String, GlobalKey> _searchKeys = {};
  bool _originalAppIcon = false;

  GlobalKey _searchKey(String title) =>
      _searchKeys.putIfAbsent(title, GlobalKey.new);

  @override
  void initState() {
    super.initState();
    if (defaultTargetPlatform == TargetPlatform.android) {
      unawaited(_loadAppIconVariant());
    }
    unawaited(
      ref.read(libraryCategoryHandlesVisibleProvider.notifier).loadPersisted(),
    );
  }

  Future<void> _loadAppIconVariant() async {
    try {
      final variant = await _appIconChannel.invokeMethod<String>('getVariant');
      if (mounted) setState(() => _originalAppIcon = variant == 'original');
    } on PlatformException {
      // Keep settings usable if the platform can't report the launcher icon.
    } on MissingPluginException {
      // This setting is Android-only.
    }
  }

  Future<void> _showAppIconPicker() async {
    final l10n = context.l10n;
    final selected = await showModalBottomSheet<String>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.auto_awesome_outlined),
              title: Text(l10n.settingsAppIconNew),
              trailing: !_originalAppIcon ? const Icon(Icons.check) : null,
              onTap: () => Navigator.of(sheetContext).pop('new'),
            ),
            ListTile(
              leading: const Icon(Icons.history),
              title: Text(l10n.settingsAppIconOriginal),
              trailing: _originalAppIcon ? const Icon(Icons.check) : null,
              onTap: () => Navigator.of(sheetContext).pop('original'),
            ),
          ],
        ),
      ),
    );
    if (selected == null || !mounted) return;
    try {
      await _appIconChannel.invokeMethod<void>('setVariant', {
        'variant': selected,
      });
      if (mounted) setState(() => _originalAppIcon = selected == 'original');
    } on PlatformException {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.l10n.settingsAppIconChangeFailed)),
        );
      }
    } on MissingPluginException {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.l10n.settingsAppIconChangeFailed)),
        );
      }
    }
  }

  Future<void> _searchSettings({
    required AppLanguage appLanguage,
    required ThemeMode themeMode,
    required AppColorTheme colorTheme,
    required int libraryColumns,
    required int filesColumns,
    required StartupScreen startupScreen,
  }) async {
    final entry = await showSearch<SettingsSearchEntry?>(
      context: context,
      delegate: SettingsSearchDelegate(context.l10n),
    );
    if (!mounted || entry == null) return;
    AppHaptics.light();
    if (entry.destination == SettingsSearchDestination.settingsHome) {
      final target = _searchKeys[entry.title]?.currentContext;
      if (target != null && target.mounted) {
        unawaited(
          Scrollable.ensureVisible(
            target,
            duration: const Duration(milliseconds: 320),
            curve: Curves.easeOutCubic,
            alignment: 0.24,
          ),
        );
      }
      return;
    }
    switch (entry.destination) {
      case SettingsSearchDestination.settingsHome:
        return;
      case SettingsSearchDestination.language:
        _showAppLanguagePicker(appLanguage);
      case SettingsSearchDestination.startup:
        _showStartupScreenPicker(startupScreen);
      case SettingsSearchDestination.theme:
        _showThemeModePicker(themeMode);
      case SettingsSearchDestination.colorTheme:
        _showColorThemePicker(colorTheme);
      case SettingsSearchDestination.filesColumns:
        showSettingsOptionPickerSheet(
          context: context,
          title: context.l10n.settingsFilesColumnsTitle,
          values: filesColumnChoices,
          selected: filesColumns,
          labelOf: (columns) => _libraryColumnsLabel(context.l10n, columns),
          onSelected: ref.read(filesColumnsProvider.notifier).setColumns,
        );
      case SettingsSearchDestination.libraryColumns:
        showSettingsOptionPickerSheet(
          context: context,
          title: context.l10n.settingsLibraryColumnsTitle,
          values: libraryColumnChoices,
          selected: libraryColumns,
          labelOf: (columns) => _libraryColumnsLabel(context.l10n, columns),
          onSelected: ref.read(libraryColumnsProvider.notifier).setColumns,
        );
      case SettingsSearchDestination.navigation:
        Navigator.of(context).push(
          namedRoute(
            'navigation_bar',
            (_) => const NavigationBarSettingsScreen(),
          ),
        );
      case SettingsSearchDestination.reading:
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => const ReadingSettingsScreen(),
          ),
        );
      case SettingsSearchDestination.backup:
        Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const BackupSettingsScreen()),
        );
      case SettingsSearchDestination.downloads:
        Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const DownloadsScreen()),
        );
      case SettingsSearchDestination.dictionary:
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => const DictionaryManagerScreen(),
          ),
        );
      case SettingsSearchDestination.serverSync:
        Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const ServerSettingsScreen()),
        );
      case SettingsSearchDestination.wanikani:
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => const WanikaniSettingsScreen(),
          ),
        );
      case SettingsSearchDestination.anki:
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => const AnkidroidSettingsScreen(),
          ),
        );
      case SettingsSearchDestination.about:
        Navigator.of(
          context,
        ).push(MaterialPageRoute<void>(builder: (_) => const AboutScreen()));
    }
  }

  @override
  Widget build(BuildContext context) {
    final appLanguage = ref.watch(appLanguageProvider);
    final themeMode = ref.watch(appThemeModeProvider);
    final colorTheme = ref.watch(appColorThemeProvider);
    final pureBlack = ref.watch(pureBlackProvider);
    final libraryColumns = ref.watch(libraryColumnsProvider);
    final filesColumns = ref.watch(filesColumnsProvider);
    final libraryCategoryHandlesVisible = ref.watch(
      libraryCategoryHandlesVisibleProvider,
    );
    final hideContinueReading = ref.watch(hideContinueReadingProvider);
    final homeTabs = ref.watch(homeTabsProvider);
    final startupScreen = ref.watch(effectiveStartupScreenProvider);
    final lookupFontSize = ref.watch(lookupFontSizeProvider);
    final lowRamMode = ref.watch(lowRamModeProvider);
    final (wanikaniLinked, wanikaniUsername) = ref.watch(
      wanikaniProvider.select((s) => (s.linked, s.snapshot?.username)),
    );
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final resolvedLocale = Localizations.localeOf(context);

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.settingsTitle),
        actions: [
          IconButton(
            tooltip: l10n.settingsSearchTitle,
            icon: const Icon(Icons.search),
            onPressed: () => _searchSettings(
              appLanguage: appLanguage,
              themeMode: themeMode,
              colorTheme: colorTheme,
              libraryColumns: libraryColumns,
              filesColumns: filesColumns,
              startupScreen: startupScreen,
            ),
          ),
        ],
      ),
      body: ListView(
        children: [
          // ── Hidden tabs: the pages the bar no longer leads to ──
          if (homeTabs.missingPages.isNotEmpty) ...[
            SettingsSectionHeader(title: l10n.settingsSectionHiddenTabs),
            for (final tab in homeTabs.missingPages)
              ListTile(
                leading: Icon(tab.icon, color: theme.colorScheme.primary),
                title: Text(tab.pageTitle(l10n)),
                trailing: const Icon(Icons.chevron_right),
                onTap: () {
                  AppHaptics.light();
                  Navigator.of(context).push(tab.pageRoute());
                },
              ),
            const Divider(),
          ],

          // ── General ──
          SettingsSectionHeader(title: l10n.settingsSectionGeneral),
          ListTile(
            key: _searchKey(l10n.settingsAppLanguageTitle),
            leading: Icon(
              Icons.translate_outlined,
              color: theme.colorScheme.primary,
            ),
            title: Text(l10n.settingsAppLanguageTitle),
            subtitle: Text(
              _currentAppLanguageLabel(l10n, appLanguage, resolvedLocale),
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              AppHaptics.light();
              _showAppLanguagePicker(appLanguage);
            },
          ),
          ListTile(
            key: _searchKey(l10n.settingsFilesColumnsTitle),
            leading: Icon(
              Icons.view_module_outlined,
              color: theme.colorScheme.primary,
            ),
            title: Text(l10n.settingsFilesColumnsTitle),
            subtitle: Text(_libraryColumnsLabel(l10n, filesColumns)),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              AppHaptics.light();
              showSettingsOptionPickerSheet(
                context: context,
                title: l10n.settingsFilesColumnsTitle,
                values: filesColumnChoices,
                selected: filesColumns,
                labelOf: (columns) => _libraryColumnsLabel(l10n, columns),
                onSelected: ref.read(filesColumnsProvider.notifier).setColumns,
              );
            },
          ),
          const Divider(),
          ListTile(
            key: _searchKey(l10n.settingsStartupScreenTitle),
            leading: Icon(
              Icons.home_outlined,
              color: theme.colorScheme.primary,
            ),
            title: Text(l10n.settingsStartupScreenTitle),
            subtitle: Text(_startupScreenLabel(l10n, startupScreen)),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              AppHaptics.light();
              _showStartupScreenPicker(startupScreen);
            },
          ),
          ListTile(
            key: _searchKey(l10n.settingsNavBarTitle),
            leading: Icon(
              Icons.call_to_action_outlined,
              color: theme.colorScheme.primary,
            ),
            title: Text(l10n.settingsNavBarTitle),
            subtitle: Text(
              homeTabs.visible
                  .map((tab) => tab.label(l10n))
                  .join(l10n.commonListSeparator),
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              AppHaptics.light();
              Navigator.of(context).push(
                namedRoute(
                  'navigation_bar',
                  (_) => const NavigationBarSettingsScreen(),
                ),
              );
            },
          ),
          if (defaultTargetPlatform == TargetPlatform.android)
            SwitchListTile(
              key: _searchKey(l10n.settingsLowRamModeTitle),
              secondary: Icon(
                Icons.memory_outlined,
                color: theme.colorScheme.primary,
              ),
              title: Text(l10n.settingsLowRamModeTitle),
              subtitle: Text(l10n.settingsLowRamModeSubtitle),
              value: lowRamMode,
              onChanged: (value) {
                AppHaptics.light();
                setLowRamMode(context, ref, on: value, source: 'settings');
              },
            ),
          const Divider(),

          // ── Appearance ──
          SettingsSectionHeader(title: l10n.settingsSectionAppearance),
          ListTile(
            key: _searchKey(l10n.settingsThemeTitle),
            leading: Icon(
              _themeModeIcon(themeMode),
              color: theme.colorScheme.primary,
            ),
            title: Text(l10n.settingsThemeTitle),
            subtitle: Text(_themeModeLabel(l10n, themeMode)),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              AppHaptics.light();
              _showThemeModePicker(themeMode);
            },
          ),
          SwitchListTile(
            key: _searchKey(l10n.settingsPureBlackTitle),
            secondary: Icon(Icons.contrast, color: theme.colorScheme.primary),
            title: Text(l10n.settingsPureBlackTitle),
            subtitle: Text(l10n.settingsPureBlackSubtitle),
            value: pureBlack,
            onChanged: (value) {
              AppHaptics.light();
              ref.read(pureBlackProvider.notifier).setPureBlack(value);
            },
          ),
          ListTile(
            key: _searchKey(l10n.settingsColorThemeTitle),
            leading: Icon(Icons.palette_outlined, color: colorTheme.seedColor),
            title: Text(l10n.settingsColorThemeTitle),
            subtitle: Text(_colorThemeLabel(l10n, colorTheme)),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              AppHaptics.light();
              _showColorThemePicker(colorTheme);
            },
          ),
          if (defaultTargetPlatform == TargetPlatform.android)
            ListTile(
              key: _searchKey(l10n.settingsAppIconTitle),
              leading: Icon(
                Icons.apps_outlined,
                color: theme.colorScheme.primary,
              ),
              title: Text(l10n.settingsAppIconTitle),
              subtitle: Text(
                _originalAppIcon
                    ? l10n.settingsAppIconOriginal
                    : l10n.settingsAppIconNew,
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () {
                AppHaptics.light();
                unawaited(_showAppIconPicker());
              },
            ),
          ListTile(
            key: _searchKey(l10n.settingsLibraryColumnsTitle),
            leading: Icon(
              Icons.grid_view_outlined,
              color: theme.colorScheme.primary,
            ),
            title: Text(l10n.settingsLibraryColumnsTitle),
            subtitle: Text(_libraryColumnsLabel(l10n, libraryColumns)),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              AppHaptics.light();
              showSettingsOptionPickerSheet(
                context: context,
                title: l10n.settingsLibraryColumnsTitle,
                values: libraryColumnChoices,
                selected: libraryColumns,
                labelOf: (columns) => _libraryColumnsLabel(l10n, columns),
                onSelected: ref
                    .read(libraryColumnsProvider.notifier)
                    .setColumns,
              );
            },
          ),
          SwitchListTile(
            key: _searchKey(l10n.settingsLibraryCategoryHandlesTitle),
            secondary: Icon(
              Icons.drag_indicator,
              color: theme.colorScheme.primary,
            ),
            title: Text(l10n.settingsLibraryCategoryHandlesTitle),
            subtitle: Text(l10n.settingsLibraryCategoryHandlesSubtitle),
            value: libraryCategoryHandlesVisible,
            onChanged: (value) {
              AppHaptics.light();
              ref
                  .read(libraryCategoryHandlesVisibleProvider.notifier)
                  .setVisible(value);
            },
          ),
          SwitchListTile(
            key: _searchKey(l10n.settingsHideContinueReadingTitle),
            secondary: Icon(
              Icons.visibility_off_outlined,
              color: theme.colorScheme.primary,
            ),
            title: Text(l10n.settingsHideContinueReadingTitle),
            subtitle: Text(l10n.settingsHideContinueReadingSubtitle),
            value: hideContinueReading,
            onChanged: (value) {
              AppHaptics.light();
              ref.read(hideContinueReadingProvider.notifier).setHidden(value);
            },
          ),
          const Divider(),

          // ── Reading ──
          SettingsSectionHeader(title: l10n.settingsSectionReading),
          ListTile(
            key: _searchKey(l10n.settingsReadingTitle),
            leading: Icon(
              Icons.menu_book_outlined,
              color: theme.colorScheme.primary,
            ),
            title: Text(l10n.settingsReadingTitle),
            subtitle: Text(l10n.settingsReadingSubtitle),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              AppHaptics.light();
              Navigator.of(context).push(
                namedRoute(
                  'reading_settings',
                  (_) => const ReadingSettingsScreen(),
                ),
              );
            },
          ),
          ListTile(
            key: _searchKey(l10n.readerFuriganaWanikani),
            leading: Icon(Icons.link, color: theme.colorScheme.primary),
            title: Text(l10n.readerFuriganaWanikani),
            subtitle: Text(
              wanikaniLinked
                  ? l10n.settingsWanikaniLinkedAs(
                      username: wanikaniUsername ?? '',
                    )
                  : l10n.settingsWanikaniSubtitle,
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              AppHaptics.light();
              Navigator.of(context).push(
                namedRoute(
                  'wanikani_settings',
                  (_) => const WanikaniSettingsScreen(),
                ),
              );
            },
          ),
          const Divider(),

          // ── Dictionary ──
          SettingsSectionHeader(title: l10n.settingsSectionDictionary),
          ListTile(
            key: _searchKey(l10n.commonManageDictionaries),
            leading: Icon(
              Icons.book_outlined,
              color: theme.colorScheme.primary,
            ),
            title: Text(l10n.commonManageDictionaries),
            subtitle: Text(l10n.settingsManageDictionariesSubtitle),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              AppHaptics.light();
              Navigator.of(context).push(
                namedRoute(
                  'dictionary_manager',
                  (_) => const DictionaryManagerScreen(),
                ),
              );
            },
          ),
          ListTile(
            key: _searchKey(l10n.settingsLookupFontSizeTitle),
            leading: Icon(Icons.text_fields, color: theme.colorScheme.primary),
            title: Text(l10n.settingsLookupFontSizeTitle),
            subtitle: Text(
              l10n.settingsPointsValue(points: lookupFontSize.round()),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Slider(
              value: lookupFontSize,
              min: LookupFontSizeNotifier.minSize,
              max: LookupFontSizeNotifier.maxSize,
              divisions: LookupFontSizeNotifier.divisions,
              label: lookupFontSize.round().toString(),
              onChanged: (value) {
                AppHaptics.light();
                ref.read(lookupFontSizeProvider.notifier).setFontSize(value);
              },
            ),
          ),
          if (!lowRamMode)
            ListTile(
              key: _searchKey(l10n.settingsSentenceTranslationTitle),
              leading: Icon(
                Icons.g_translate_outlined,
                color: theme.colorScheme.primary,
              ),
              title: Text(l10n.settingsSentenceTranslationTitle),
              subtitle: Text(
                _sentenceTranslationLabel(
                  l10n,
                  ref.watch(sentenceTranslationModeProvider),
                ),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () {
                AppHaptics.light();
                _showSentenceTranslationPicker(
                  ref.read(sentenceTranslationModeProvider),
                );
              },
            ),
          if (GemmaTranslation.supported && !lowRamMode)
            ListTile(
              key: _searchKey(l10n.settingsTranslationModelTitle),
              leading: Icon(
                Icons.auto_awesome_outlined,
                color: theme.colorScheme.primary,
              ),
              title: Text(l10n.settingsTranslationModelTitle),
              // Android only, so iOS never builds the Gemma provider.
              // Whole percents only: the download reports every chunk, and
              // this rebuilds the whole screen.
              subtitle: Text(switch (ref.watch(
                gemmaDownloadProvider.select(
                  (s) =>
                      s is GemmaDownloading ? (s.fraction * 100).floor() : null,
                ),
              )) {
                final int percent => l10n.translationHighQualityDownloading(
                  percent: '$percent',
                ),
                null => switch (ref.watch(translationModelProvider)) {
                  TranslationModelChoice.standard =>
                    l10n.translationModelStandard,
                  TranslationModelChoice.high => l10n.translationModelHigh,
                },
              }),
              trailing: const Icon(Icons.chevron_right),
              onTap: () {
                AppHaptics.light();
                _showTranslationModelPicker();
              },
            ),
          SwitchListTile(
            key: _searchKey(l10n.settingsFilterRomanLetterEntriesTitle),
            secondary: Icon(Icons.abc, color: theme.colorScheme.primary),
            title: Text(l10n.settingsFilterRomanLetterEntriesTitle),
            subtitle: Text(l10n.settingsFilterRomanLetterEntriesSubtitle),
            value: ref.watch(filterRomanLettersProvider),
            onChanged: (value) {
              AppHaptics.light();
              ref.read(filterRomanLettersProvider.notifier).setFilter(value);
            },
          ),
          SwitchListTile(
            key: _searchKey(l10n.settingsAutoFocusSearchTitle),
            secondary: Icon(
              Icons.keyboard_outlined,
              color: theme.colorScheme.primary,
            ),
            title: Text(l10n.settingsAutoFocusSearchTitle),
            subtitle: Text(l10n.settingsAutoFocusSearchSubtitle),
            value: ref.watch(autoFocusSearchProvider),
            onChanged: (value) {
              AppHaptics.light();
              ref.read(autoFocusSearchProvider.notifier).setAutoFocus(value);
            },
          ),
          SettingsSectionHeader(title: l10n.freeBooksTitle),
          SwitchListTile(
            key: _searchKey(l10n.freeBooksNovelRankingsSettingTitle),
            secondary: Icon(
              Icons.leaderboard_outlined,
              color: theme.colorScheme.primary,
            ),
            title: Text(l10n.freeBooksNovelRankingsSettingTitle),
            subtitle: Text(l10n.freeBooksNovelRankingsSettingSubtitle),
            value: ref.watch(showNovelRankingsWhenSearchEmptyProvider),
            onChanged: (value) {
              AppHaptics.light();
              ref
                  .read(showNovelRankingsWhenSearchEmptyProvider.notifier)
                  .setEnabled(value);
            },
          ),
          const Divider(),

          // ── Vocabulary & Export ──
          if (ref.watch(ankidroidAvailableProvider)) ...[
            SettingsSectionHeader(title: l10n.settingsSectionVocabularyExport),
            ListTile(
              key: _searchKey(
                l10n.settingsAnkiDroidIntegrationTitle(app: ankiAppName),
              ),
              leading: Icon(
                Icons.electric_bolt_outlined,
                color: theme.colorScheme.primary,
              ),
              title: Text(
                l10n.settingsAnkiDroidIntegrationTitle(app: ankiAppName),
              ),
              subtitle: Text(l10n.settingsAnkiDroidIntegrationSubtitle),
              trailing: const Icon(Icons.chevron_right),
              onTap: () {
                AppHaptics.light();
                Navigator.of(context).push(
                  namedRoute(
                    'anki_settings',
                    (_) => const AnkidroidSettingsScreen(),
                  ),
                );
              },
            ),
            const Divider(),
          ],

          // ── Server sync ──
          SettingsSectionHeader(title: l10n.settingsSectionServerSync),
          ListTile(
            key: _searchKey(l10n.settingsServerSyncTitle),
            leading: Icon(Icons.dns_outlined, color: theme.colorScheme.primary),
            title: Text(l10n.settingsServerSyncTitle),
            subtitle: Text(l10n.settingsServerSyncSubtitle),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              AppHaptics.light();
              Navigator.of(context).push(
                namedRoute(
                  'server_settings',
                  (_) => const ServerSettingsScreen(),
                ),
              );
            },
          ),
          const Divider(),

          // ── Downloads ──
          SettingsSectionHeader(title: l10n.settingsSectionDownloads),
          ListTile(
            key: _searchKey(l10n.downloadsTitle),
            leading: Icon(
              Icons.download_outlined,
              color: theme.colorScheme.primary,
            ),
            title: Text(l10n.downloadsTitle),
            subtitle: Text(l10n.settingsDownloadsSubtitle),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              AppHaptics.light();
              Navigator.of(
                context,
              ).push(namedRoute('downloads', (_) => const DownloadsScreen()));
            },
          ),
          const Divider(),

          // ── Backup & Restore ──
          SettingsSectionHeader(title: l10n.settingsSectionBackupRestore),
          ListTile(
            key: _searchKey(l10n.settingsBackupRestoreTitle),
            leading: Icon(
              Icons.backup_outlined,
              color: theme.colorScheme.primary,
            ),
            title: Text(l10n.settingsBackupRestoreTitle),
            subtitle: Text(l10n.settingsBackupRestoreSubtitle),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              AppHaptics.light();
              Navigator.of(context).push(
                namedRoute(
                  'backup_settings',
                  (_) => const BackupSettingsScreen(),
                ),
              );
            },
          ),
          const Divider(),

          // ── Feedback & About ──
          SettingsSectionHeader(title: l10n.settingsSectionAboutFeedback),
          ListTile(
            key: _searchKey(l10n.feedbackTitle),
            leading: Icon(
              Icons.feedback_outlined,
              color: theme.colorScheme.primary,
            ),
            title: Text(l10n.feedbackTitle),
            subtitle: Text(l10n.settingsSendFeedbackSubtitle),
            trailing: const Icon(Icons.chevron_right),
            onTap: () async {
              AppHaptics.light();
              final result = await Navigator.of(context).push<bool>(
                namedRoute('feedback', (_) => const FeedbackScreen()),
              );
              if (!context.mounted) return;
              if (result == true) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(l10n.settingsFeedbackThanks),
                    behavior: SnackBarBehavior.floating,
                    duration: const Duration(seconds: 2),
                  ),
                );
              } else if (result == false) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(l10n.settingsFeedbackFailed),
                    behavior: SnackBarBehavior.floating,
                    duration: const Duration(seconds: 3),
                  ),
                );
              }
            },
          ),
          ListTile(
            key: _searchKey(l10n.settingsDocumentationTitle),
            leading: Icon(
              Icons.menu_book_outlined,
              color: theme.colorScheme.primary,
            ),
            title: Text(l10n.settingsDocumentationTitle),
            subtitle: Text(l10n.settingsDocumentationSubtitle),
            trailing: const Icon(Icons.open_in_new, size: 20),
            onTap: () {
              AppHaptics.light();
              launchUrl(
                AppLinks.documentation,
                mode: LaunchMode.externalApplication,
              );
            },
          ),
          ListTile(
            key: _searchKey(l10n.settingsAboutMekuruTitle),
            leading: Icon(Icons.info_outline, color: theme.colorScheme.primary),
            title: Text(l10n.settingsAboutMekuruTitle),
            subtitle: Text(l10n.settingsAboutMekuruSubtitle),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              AppHaptics.light();
              Navigator.of(
                context,
              ).push(namedRoute('about', (_) => const AboutScreen()));
            },
          ),
          const SizedBox(height: 16),
        ],
      ),
    );
  }

  // ── Helpers ──

  static IconData _themeModeIcon(ThemeMode mode) => switch (mode) {
    ThemeMode.light => Icons.light_mode,
    ThemeMode.dark => Icons.dark_mode,
    ThemeMode.system => Icons.brightness_auto,
  };

  static String _themeModeLabel(AppLocalizations l10n, ThemeMode mode) =>
      switch (mode) {
        ThemeMode.light => l10n.settingsThemeLight,
        ThemeMode.dark => l10n.settingsThemeDark,
        ThemeMode.system => l10n.settingsThemeSystemDefault,
      };

  static String _startupScreenLabel(
    AppLocalizations l10n,
    StartupScreen screen,
  ) => screen == StartupScreen.lastRead
      ? l10n.settingsStartupScreenLastRead
      : screen.tab.label(l10n);

  static String _currentAppLanguageLabel(
    AppLocalizations l10n,
    AppLanguage language,
    Locale resolvedLocale,
  ) {
    return switch (language) {
      AppLanguage.system => l10n.settingsAppLanguageSystemValue(
        language: _resolvedAppLanguageLabel(l10n, resolvedLocale),
      ),
      _ => _appLanguageLabel(l10n, language),
    };
  }

  static String _resolvedAppLanguageLabel(
    AppLocalizations l10n,
    Locale locale,
  ) {
    return switch (locale.languageCode) {
      'es' => l10n.settingsAppLanguageSpanish,
      'id' => l10n.settingsAppLanguageIndonesian,
      'ja' => l10n.settingsAppLanguageJapanese,
      'zh' => l10n.settingsAppLanguageSimplifiedChinese,
      _ => l10n.settingsAppLanguageEnglish,
    };
  }

  static String _appLanguageLabel(
    AppLocalizations l10n,
    AppLanguage language,
  ) => switch (language) {
    AppLanguage.system => l10n.settingsThemeSystemDefault,
    AppLanguage.english => l10n.settingsAppLanguageEnglish,
    AppLanguage.spanish => l10n.settingsAppLanguageSpanish,
    AppLanguage.indonesian => l10n.settingsAppLanguageIndonesian,
    AppLanguage.japanese => l10n.settingsAppLanguageJapanese,
    AppLanguage.simplifiedChinese => l10n.settingsAppLanguageSimplifiedChinese,
  };

  static String _colorThemeLabel(AppLocalizations l10n, AppColorTheme theme) =>
      switch (theme) {
        AppColorTheme.mekuruRed => l10n.settingsColorThemeMekuruRed,
        AppColorTheme.indigo => l10n.settingsColorThemeIndigo,
        AppColorTheme.teal => l10n.settingsColorThemeTeal,
        AppColorTheme.deepPurple => l10n.settingsColorThemeDeepPurple,
        AppColorTheme.blue => l10n.settingsColorThemeBlue,
        AppColorTheme.green => l10n.settingsColorThemeGreen,
        AppColorTheme.orange => l10n.settingsColorThemeOrange,
        AppColorTheme.pink => l10n.settingsColorThemePink,
        AppColorTheme.blueGrey => l10n.settingsColorThemeBlueGrey,
        AppColorTheme.whiteGrey => l10n.settingsColorThemeWhiteGrey,
        AppColorTheme.white => l10n.settingsColorThemeWhite,
      };

  String _libraryColumnsLabel(AppLocalizations l10n, int columns) =>
      columns == 0 ? l10n.settingsLibraryColumnsAuto : '$columns';

  void _showThemeModePicker(ThemeMode currentMode) {
    final l10n = context.l10n;

    showSettingsOptionPickerSheet(
      context: context,
      title: l10n.settingsThemeTitle,
      values: ThemeMode.values,
      selected: currentMode,
      labelOf: (mode) => _themeModeLabel(l10n, mode),
      iconOf: _themeModeIcon,
      onSelected: (mode) =>
          ref.read(appThemeModeProvider.notifier).setThemeMode(mode),
    );
  }

  void _showAppLanguagePicker(AppLanguage currentLanguage) {
    final l10n = context.l10n;

    showSettingsOptionPickerSheet(
      context: context,
      title: l10n.settingsAppLanguageTitle,
      values: AppLanguage.values,
      selected: currentLanguage,
      labelOf: (language) => _appLanguageLabel(l10n, language),
      onSelected: (language) =>
          ref.read(appLanguageProvider.notifier).setAppLanguage(language),
    );
  }

  void _showColorThemePicker(AppColorTheme currentTheme) {
    final l10n = context.l10n;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => DraggableScrollableSheet(
        initialChildSize: 0.6,
        minChildSize: 0.4,
        maxChildSize: 0.8,
        expand: false,
        builder: (_, scrollController) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  l10n.settingsColorThemeTitle,
                  style: Theme.of(sheetContext).textTheme.titleMedium,
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: ListView(
                  controller: scrollController,
                  children: [
                    for (final option in AppColorTheme.values)
                      ListTile(
                        leading: Container(
                          width: 24,
                          height: 24,
                          decoration: BoxDecoration(
                            color: option.seedColor,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: Theme.of(
                                sheetContext,
                              ).colorScheme.outlineVariant,
                            ),
                          ),
                        ),
                        title: Text(_colorThemeLabel(l10n, option)),
                        trailing: currentTheme == option
                            ? Icon(
                                Icons.check,
                                color: Theme.of(context).colorScheme.primary,
                              )
                            : null,
                        onTap: () {
                          AppHaptics.medium();
                          ref
                              .read(appColorThemeProvider.notifier)
                              .setColorTheme(option);
                          Navigator.of(sheetContext).pop();
                        },
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showStartupScreenPicker(StartupScreen current) {
    final l10n = context.l10n;

    showSettingsOptionPickerSheet(
      context: context,
      title: l10n.settingsStartupScreenTitle,
      // Only the tabs the bar shows, in its order.
      values: [
        ...ref.read(homeTabsProvider).visible.map(StartupScreen.forTab),
        StartupScreen.lastRead,
      ],
      selected: current,
      labelOf: (option) => _startupScreenLabel(l10n, option),
      iconOf: _startupScreenIcon,
      onSelected: (option) =>
          ref.read(startupScreenProvider.notifier).setStartupScreen(option),
    );
  }

  static String _sentenceTranslationLabel(
    AppLocalizations l10n,
    SentenceTranslationMode mode,
  ) => switch (mode) {
    SentenceTranslationMode.shown => l10n.settingsSentenceTranslationShown,
    SentenceTranslationMode.hidden => l10n.settingsSentenceTranslationHidden,
    SentenceTranslationMode.off => l10n.settingsSentenceTranslationOff,
  };

  void _showSentenceTranslationPicker(SentenceTranslationMode current) {
    final l10n = context.l10n;

    showSettingsOptionPickerSheet(
      context: context,
      title: l10n.settingsSentenceTranslationTitle,
      values: SentenceTranslationMode.values,
      selected: current,
      labelOf: (mode) => _sentenceTranslationLabel(l10n, mode),
      onSelected: (mode) async {
        // Turning it back on is when a struggling phone hears about it.
        if (current == SentenceTranslationMode.off &&
            mode != SentenceTranslationMode.off &&
            !await confirmTranslationMemory(context)) {
          return;
        }
        if (!mounted) return;
        ref.read(sentenceTranslationModeProvider.notifier).setMode(mode);
      },
    );
  }

  static String _gemmaDownloading(AppLocalizations l10n, double fraction) =>
      l10n.translationHighQualityDownloading(
        percent: '${(fraction * 100).floor()}',
      );

  /// Set from the tap until the sheet closes: the disk check before the
  /// sheet leaves time for a second tap.
  var _modelPickerOpen = false;

  Future<void> _showTranslationModelPicker() async {
    if (_modelPickerOpen) return;
    _modelPickerOpen = true;
    try {
      await _showTranslationModelSheet();
    } finally {
      _modelPickerOpen = false;
    }
  }

  Future<void> _showTranslationModelSheet() async {
    final gemma = ref.read(gemmaDownloadProvider.notifier);
    // The sheet shows the model's state as it opens: the provider's first
    // check may still be running. Only from Not installed, so a failed
    // download keeps its error.
    if (ref.read(gemmaDownloadProvider) is GemmaNotInstalled) {
      await gemma.refresh();
    }
    if (!mounted) return;
    final l10n = context.l10n;
    final download = ref.read(gemmaDownloadProvider);
    await showSettingsOptionPickerSheet(
      context: context,
      title: l10n.settingsTranslationModelTitle,
      values: TranslationModelChoice.values,
      selected: ref.read(translationModelProvider),
      labelOf: (choice) => switch (choice) {
        TranslationModelChoice.standard => l10n.translationModelStandardOption(
          size: translationDownloadSize(
            translationTargetFor(Localizations.localeOf(context)),
          ),
        ),
        TranslationModelChoice.high => l10n.translationModelHighOption(
          size: GemmaTranslation.downloadSize(),
        ),
      },
      subtitleOf: (choice) => choice == TranslationModelChoice.standard
          ? null
          : switch (download) {
              GemmaInstalled() => null,
              GemmaDownloading(:final fraction) => _gemmaDownloading(
                l10n,
                fraction,
              ),
              _ => l10n.translationModelHighDownloadFirst(
                size: GemmaTranslation.downloadSize(),
              ),
            },
      enabledOf: (choice) =>
          choice == TranslationModelChoice.standard ||
          download is! GemmaDownloading,
      onSelected: (choice) async {
        if (choice == TranslationModelChoice.standard) {
          // Already Standard: a download toward High goes on. The Downloads
          // row is where it is cancelled.
          if (ref.read(translationModelProvider) == choice) return;
          ref.read(translationModelProvider.notifier).setChoice(choice);
          unawaited(GemmaTranslation.instance.close());
          // The partial file stays, so picking High again resumes it.
          gemma.cancel();
          return;
        }
        await gemma.refresh();
        if (!mounted) return;
        final installed = ref.read(gemmaDownloadProvider) is GemmaInstalled;
        if (!await confirmHighQualityMemory(context) || !mounted) return;
        if (installed) {
          ref.read(translationModelProvider.notifier).setChoice(choice);
          return;
        }
        await askThenStartHighQuality(context, gemma);
      },
    );
  }

  static IconData _startupScreenIcon(StartupScreen screen) =>
      screen == StartupScreen.lastRead
      ? Icons.menu_book_outlined
      : screen.tab.icon;
}
