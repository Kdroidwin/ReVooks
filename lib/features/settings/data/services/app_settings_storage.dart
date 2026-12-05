import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum AppLanguage {
  system('system'),
  english('en'),
  spanish('es'),
  indonesian('id'),
  japanese('ja'),
  simplifiedChinese('zh_Hans');

  const AppLanguage(this.storageValue);

  final String storageValue;

  static AppLanguage fromStorageValue(String? value) {
    for (final language in values) {
      if (language.storageValue == value) {
        return language;
      }
    }
    return AppLanguage.system;
  }
}

Locale? appLanguageLocaleOverride(AppLanguage language) {
  return switch (language) {
    AppLanguage.system => null,
    AppLanguage.english => const Locale('en'),
    AppLanguage.spanish => const Locale('es'),
    AppLanguage.indonesian => const Locale('id'),
    AppLanguage.japanese => const Locale('ja'),
    AppLanguage.simplifiedChinese => const Locale.fromSubtags(
      languageCode: 'zh',
      scriptCode: 'Hans',
    ),
  };
}

Locale resolveSupportedAppLocale(
  Locale? preferredLocale,
  Iterable<Locale> supportedLocales,
) {
  final supported = supportedLocales.toList(growable: false);
  if (supported.isEmpty) {
    return const Locale('en');
  }

  final englishFallback = _fallbackEnglishLocale(supported);
  if (preferredLocale == null) {
    return englishFallback;
  }

  for (final locale in supported) {
    if (_sameLocale(locale, preferredLocale)) {
      return locale;
    }
  }

  if (preferredLocale.languageCode == 'zh') {
    return _resolveSupportedChineseLocale(preferredLocale, supported) ??
        englishFallback;
  }

  for (final locale in supported) {
    if (locale.languageCode == preferredLocale.languageCode &&
        (locale.scriptCode == null || locale.scriptCode!.isEmpty) &&
        (locale.countryCode == null || locale.countryCode!.isEmpty)) {
      return locale;
    }
  }

  return englishFallback;
}

Locale _fallbackEnglishLocale(List<Locale> supportedLocales) {
  for (final locale in supportedLocales) {
    if (locale.languageCode == 'en') {
      return locale;
    }
  }
  return supportedLocales.first;
}

Locale? _resolveSupportedChineseLocale(
  Locale preferredLocale,
  List<Locale> supportedLocales,
) {
  Locale? baseChineseLocale;
  Locale? simplifiedChineseLocale;

  for (final locale in supportedLocales) {
    if (locale.languageCode != 'zh') continue;
    if (locale.scriptCode == 'Hans') {
      simplifiedChineseLocale = locale;
    } else if ((locale.scriptCode == null || locale.scriptCode!.isEmpty) &&
        (locale.countryCode == null || locale.countryCode!.isEmpty)) {
      baseChineseLocale = locale;
    }
  }

  if (preferredLocale.scriptCode == 'Hans') {
    return simplifiedChineseLocale ?? baseChineseLocale;
  }
  if (preferredLocale.scriptCode == 'Hant') {
    return null;
  }

  switch (preferredLocale.countryCode) {
    case 'CN':
    case 'SG':
      return simplifiedChineseLocale ?? baseChineseLocale;
    case 'TW':
    case 'HK':
    case 'MO':
      return null;
  }

  if ((preferredLocale.scriptCode == null ||
          preferredLocale.scriptCode!.isEmpty) &&
      (preferredLocale.countryCode == null ||
          preferredLocale.countryCode!.isEmpty)) {
    return baseChineseLocale ?? simplifiedChineseLocale;
  }

  return null;
}

bool _sameLocale(Locale a, Locale b) {
  return a.languageCode == b.languageCode &&
      (a.scriptCode ?? '') == (b.scriptCode ?? '') &&
      (a.countryCode ?? '') == (b.countryCode ?? '');
}

/// Abstract interface for app-level settings persistence.
abstract class AppSettingsStorage {
  Future<AppLanguage?> loadAppLanguage();
  Future<void> saveAppLanguage(AppLanguage language);
  Future<ThemeMode?> loadThemeMode();
  Future<void> saveThemeMode(ThemeMode mode);
  Future<String?> loadSortOrder();
  Future<void> saveSortOrder(String order);
  Future<int?> loadLibraryColumns();
  Future<void> saveLibraryColumns(int columns);
  Future<int?> loadFilesColumns();
  Future<void> saveFilesColumns(int columns);
  Future<double?> loadLookupFontSize();
  Future<void> saveLookupFontSize(double size);
  Future<List<String>> loadSearchHistory();
  Future<void> saveSearchHistory(List<String> history);
  Future<bool?> loadFilterRomanLetters();
  Future<void> saveFilterRomanLetters(bool value);
  Future<String?> loadAnkidroidConfig();
  Future<void> saveAnkidroidConfig(String configJson);
  Future<String?> loadStartupScreen();
  Future<void> saveStartupScreen(String screen);
  Future<String?> loadHomeTabs();
  Future<void> saveHomeTabs(String layoutJson);
  Future<bool?> loadNavigationBarLabelsVisible();
  Future<void> saveNavigationBarLabelsVisible(bool visible);
  Future<bool?> loadFloatingBottomNavigation();
  Future<void> saveFloatingBottomNavigation(bool enabled);
  Future<bool?> loadFloatingBottomNavigationRaised();
  Future<void> saveFloatingBottomNavigationRaised(bool enabled);
  Future<bool?> loadFloatingBottomNavigationBlur();
  Future<void> saveFloatingBottomNavigationBlur(bool enabled);
  Future<bool?> loadHideContinueReading();
  Future<void> saveHideContinueReading(bool hidden);
  Future<String?> loadSentenceTranslationMode();
  Future<void> saveSentenceTranslationMode(String mode);
  Future<String?> loadTranslationModel();
  Future<void> saveTranslationModel(String model);
  Future<bool?> loadAutoFocusSearch();
  Future<void> saveAutoFocusSearch(bool value);
  Future<bool?> loadShowNovelRankingsWhenSearchEmpty();
  Future<void> saveShowNovelRankingsWhenSearchEmpty(bool value);
  Future<bool?> loadLowRamMode();
  Future<void> saveLowRamMode(bool value);
  Future<bool?> loadLowRamHintNever();
  Future<void> saveLowRamHintNever(bool value);
  Future<DateTime?> loadLowRamHintLastShown();
  Future<void> saveLowRamHintLastShown(DateTime value);
  Future<String?> loadColorTheme();
  Future<void> saveColorTheme(String theme);
  Future<String?> loadMainLibraryName();
  Future<void> saveMainLibraryName(String name);
  Future<List<int>> loadLibraryCategoryOrder();
  Future<void> saveLibraryCategoryOrder(List<int> ids);
  Future<bool?> loadPureBlack();
  Future<void> savePureBlack(bool value);
  Future<int?> loadAutoCropWhiteThreshold();
  Future<void> saveAutoCropWhiteThreshold(int value);
  Future<String?> loadOcrServerUrl();
  Future<void> saveOcrServerUrl(String url);
  Future<bool?> loadOcrServerAllowSelfSigned();
  Future<void> saveOcrServerAllowSelfSigned(bool value);
}

/// Holds theme values, Low RAM mode and the bottom-bar layout pre-loaded in
/// [main] so Riverpod notifiers can use them as initial state on the very
/// first frame (no async gap).
class PreloadedAppSettings {
  static AppLanguage initialAppLanguage = AppLanguage.system;
  static ThemeMode initialThemeMode = ThemeMode.dark;
  static String? initialColorThemeName;
  static bool initialLowRamMode = false;
  static String? initialHomeTabs;
  static bool initialPureBlack = false;
  static bool initialNavigationBarLabelsVisible = true;
  static bool initialFloatingBottomNavigation = false;
  static bool initialFloatingBottomNavigationRaised = true;
  static bool initialFloatingBottomNavigationBlur = false;
  static bool initialHideContinueReading = true;
  static String? initialMainLibraryName;
  static List<int> initialLibraryCategoryOrder = const [];

  static void setAppLanguageFromValue(String? language) {
    initialAppLanguage = AppLanguage.fromStorageValue(language);
  }

  static void setThemeModeFromName(String? themeStr) {
    initialThemeMode = switch (themeStr) {
      'light' => ThemeMode.light,
      'system' => ThemeMode.system,
      _ => ThemeMode.dark,
    };
  }

  static void setColorThemeName(String? name) {
    initialColorThemeName = name;
  }

  /// Call once in [main] before [runApp].
  static Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();

    setAppLanguageFromValue(prefs.getString('app.language'));
    setThemeModeFromName(prefs.getString('app.theme_mode'));
    setColorThemeName(prefs.getString('app.color_theme'));
    initialMainLibraryName = prefs
        .getString(SharedPreferencesAppSettingsStorage.mainLibraryNameKey)
        ?.trim();
    if (initialMainLibraryName?.isEmpty ?? false) {
      initialMainLibraryName = null;
    }
    final orderJson = prefs.getString(
      SharedPreferencesAppSettingsStorage.libraryCategoryOrderKey,
    );
    initialLibraryCategoryOrder = _decodeIntList(orderJson);
    initialPureBlack =
        prefs.getBool(SharedPreferencesAppSettingsStorage.pureBlackKey) ??
        false;
    initialLowRamMode =
        prefs.getBool(SharedPreferencesAppSettingsStorage.lowRamModeKey) ??
        false;
    initialHomeTabs = prefs.getString(
      SharedPreferencesAppSettingsStorage.homeTabsKey,
    );
    initialNavigationBarLabelsVisible =
        prefs.getBool(
          SharedPreferencesAppSettingsStorage.navigationBarLabelsVisibleKey,
        ) ??
        true;
    initialFloatingBottomNavigation =
        prefs.getBool(
          SharedPreferencesAppSettingsStorage.floatingBottomNavigationKey,
        ) ??
        false;
    initialFloatingBottomNavigationRaised =
        prefs.getBool(
          SharedPreferencesAppSettingsStorage.floatingBottomNavigationRaisedKey,
        ) ??
        true;
    initialFloatingBottomNavigationBlur =
        prefs.getBool(
          SharedPreferencesAppSettingsStorage.floatingBottomNavigationBlurKey,
        ) ??
        false;
    initialHideContinueReading =
        prefs.getBool(
          SharedPreferencesAppSettingsStorage.hideContinueReadingKey,
        ) ??
        true;
  }
}

/// SharedPreferences-backed implementation of [AppSettingsStorage].
class SharedPreferencesAppSettingsStorage implements AppSettingsStorage {
  static const _appLanguageKey = 'app.language';
  static const _themeModeKey = 'app.theme_mode';
  static const _sortOrderKey = 'app.library_sort_order';
  static const _libraryColumnsKey = 'app.library_columns';
  static const _filesColumnsKey = 'app.files_columns';
  static const _lookupFontSizeKey = 'app.lookup_font_size';
  static const _searchHistoryKey = 'app.dictionary_search_history';
  static const _filterRomanLettersKey = 'app.filter_roman_letters';
  static const _ankidroidConfigKey = 'app.ankidroid_config';
  static const _startupScreenKey = 'app.startup_screen';

  /// JSON text, not a string list: a light restore drops list values.
  static const homeTabsKey = 'app.home_tabs';
  static const navigationBarLabelsVisibleKey =
      'app.navigation_bar_labels_visible';
  static const floatingBottomNavigationKey = 'app.floating_bottom_navigation';
  static const floatingBottomNavigationRaisedKey =
      'app.floating_bottom_navigation_raised';
  static const floatingBottomNavigationBlurKey =
      'app.floating_bottom_navigation_blur';
  static const hideContinueReadingKey = 'app.hide_continue_reading';
  static const mainLibraryNameKey = 'app.main_library_name';
  static const libraryCategoryOrderKey = 'app.library_category_order';
  static const _sentenceTranslationModeKey = 'app.sentence_translation_mode';
  static const _translationModelKey = 'app.translation_model';
  static const _autoFocusSearchKey = 'app.auto_focus_search';
  static const _showNovelRankingsWhenSearchEmptyKey =
      'app.show_novel_rankings_when_search_empty';

  /// Low RAM mode and its offer belong to the device, not to the library:
  /// left out of [allKeys], and kept by a full restore.
  static const lowRamModeKey = 'app.low_ram_mode';
  static const lowRamHintNeverKey = 'app.low_ram_hint_never';
  static const lowRamHintLastShownKey = 'app.low_ram_hint_last_shown';

  static const _colorThemeKey = 'app.color_theme';
  static const pureBlackKey = 'app.pure_black';
  static const _autoCropWhiteThresholdKey = 'app.auto_crop_white_threshold';
  static const _ocrServerUrlKey = 'app.ocr_server_url';
  static const _ocrServerAllowSelfSignedKey =
      'app.ocr_server_allow_self_signed';

  /// Every SharedPreferences key this storage reads or writes, but the
  /// device's own (Low RAM mode). The backup service derives its app key
  /// list from this, so a key added here is automatically included in
  /// backups.
  static const List<String> allKeys = [
    _appLanguageKey,
    _themeModeKey,
    _sortOrderKey,
    _libraryColumnsKey,
    _filesColumnsKey,
    _lookupFontSizeKey,
    _searchHistoryKey,
    _filterRomanLettersKey,
    _ankidroidConfigKey,
    _startupScreenKey,
    homeTabsKey,
    navigationBarLabelsVisibleKey,
    floatingBottomNavigationKey,
    floatingBottomNavigationRaisedKey,
    floatingBottomNavigationBlurKey,
    hideContinueReadingKey,
    mainLibraryNameKey,
    libraryCategoryOrderKey,
    _sentenceTranslationModeKey,
    _translationModelKey,
    _autoFocusSearchKey,
    _showNovelRankingsWhenSearchEmptyKey,
    _colorThemeKey,
    pureBlackKey,
    _autoCropWhiteThresholdKey,
    _ocrServerUrlKey,
    _ocrServerAllowSelfSignedKey,
  ];

  @override
  Future<AppLanguage?> loadAppLanguage() async {
    final prefs = await SharedPreferences.getInstance();
    final value = prefs.getString(_appLanguageKey);
    if (value == null) return null;
    return AppLanguage.fromStorageValue(value);
  }

  @override
  Future<void> saveAppLanguage(AppLanguage language) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_appLanguageKey, language.storageValue);
  }

  @override
  Future<ThemeMode?> loadThemeMode() async {
    final prefs = await SharedPreferences.getInstance();
    final value = prefs.getString(_themeModeKey);
    if (value == null) return null;
    return switch (value) {
      'light' => ThemeMode.light,
      'system' => ThemeMode.system,
      _ => ThemeMode.dark,
    };
  }

  @override
  Future<void> saveThemeMode(ThemeMode mode) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_themeModeKey, mode.name);
  }

  @override
  Future<String?> loadSortOrder() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_sortOrderKey);
  }

  @override
  Future<void> saveSortOrder(String order) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_sortOrderKey, order);
  }

  @override
  Future<int?> loadLibraryColumns() async {
    final prefs = await SharedPreferences.getInstance();
    // A restored backup can hold any type under this key; getInt would throw.
    final value = prefs.get(_libraryColumnsKey);
    return value is int ? value : null;
  }

  @override
  Future<void> saveLibraryColumns(int columns) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_libraryColumnsKey, columns);
  }

  @override
  Future<int?> loadFilesColumns() async {
    final prefs = await SharedPreferences.getInstance();
    final value = prefs.get(_filesColumnsKey);
    return value is int ? value : null;
  }

  @override
  Future<void> saveFilesColumns(int columns) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_filesColumnsKey, columns);
  }

  @override
  Future<double?> loadLookupFontSize() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getDouble(_lookupFontSizeKey);
  }

  @override
  Future<void> saveLookupFontSize(double size) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_lookupFontSizeKey, size);
  }

  @override
  Future<List<String>> loadSearchHistory() async {
    final prefs = await SharedPreferences.getInstance();
    final value = prefs.getString(_searchHistoryKey);
    if (value == null) return [];
    try {
      final decoded = jsonDecode(value);
      return (decoded as List<dynamic>).cast<String>();
    } catch (_) {
      return [];
    }
  }

  @override
  Future<void> saveSearchHistory(List<String> history) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_searchHistoryKey, jsonEncode(history));
  }

  @override
  Future<bool?> loadFilterRomanLetters() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_filterRomanLettersKey);
  }

  @override
  Future<void> saveFilterRomanLetters(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_filterRomanLettersKey, value);
  }

  @override
  Future<String?> loadAnkidroidConfig() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_ankidroidConfigKey);
  }

  @override
  Future<void> saveAnkidroidConfig(String configJson) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_ankidroidConfigKey, configJson);
  }

  @override
  Future<String?> loadStartupScreen() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_startupScreenKey);
  }

  @override
  Future<void> saveStartupScreen(String screen) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_startupScreenKey, screen);
  }

  @override
  Future<String?> loadHomeTabs() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(homeTabsKey);
  }

  @override
  Future<void> saveHomeTabs(String layoutJson) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(homeTabsKey, layoutJson);
  }

  @override
  Future<bool?> loadNavigationBarLabelsVisible() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(navigationBarLabelsVisibleKey);
  }

  @override
  Future<void> saveNavigationBarLabelsVisible(bool visible) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(navigationBarLabelsVisibleKey, visible);
  }

  @override
  Future<bool?> loadFloatingBottomNavigation() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(floatingBottomNavigationKey);
  }

  @override
  Future<void> saveFloatingBottomNavigation(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(floatingBottomNavigationKey, enabled);
  }

  @override
  Future<bool?> loadFloatingBottomNavigationRaised() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(floatingBottomNavigationRaisedKey);
  }

  @override
  Future<void> saveFloatingBottomNavigationRaised(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(floatingBottomNavigationRaisedKey, enabled);
  }

  @override
  Future<bool?> loadFloatingBottomNavigationBlur() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(floatingBottomNavigationBlurKey);
  }

  @override
  Future<void> saveFloatingBottomNavigationBlur(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(floatingBottomNavigationBlurKey, enabled);
  }

  @override
  Future<bool?> loadHideContinueReading() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(hideContinueReadingKey);
  }

  @override
  Future<void> saveHideContinueReading(bool hidden) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(hideContinueReadingKey, hidden);
  }

  @override
  Future<String?> loadSentenceTranslationMode() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_sentenceTranslationModeKey);
  }

  @override
  Future<void> saveSentenceTranslationMode(String mode) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_sentenceTranslationModeKey, mode);
  }

  @override
  Future<String?> loadTranslationModel() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_translationModelKey);
  }

  @override
  Future<void> saveTranslationModel(String model) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_translationModelKey, model);
  }

  @override
  Future<bool?> loadAutoFocusSearch() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_autoFocusSearchKey);
  }

  @override
  Future<void> saveAutoFocusSearch(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_autoFocusSearchKey, value);
  }

  @override
  Future<bool?> loadShowNovelRankingsWhenSearchEmpty() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_showNovelRankingsWhenSearchEmptyKey);
  }

  @override
  Future<void> saveShowNovelRankingsWhenSearchEmpty(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_showNovelRankingsWhenSearchEmptyKey, value);
  }

  @override
  Future<bool?> loadLowRamMode() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(lowRamModeKey);
  }

  @override
  Future<void> saveLowRamMode(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(lowRamModeKey, value);
  }

  @override
  Future<bool?> loadLowRamHintNever() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(lowRamHintNeverKey);
  }

  @override
  Future<void> saveLowRamHintNever(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(lowRamHintNeverKey, value);
  }

  @override
  Future<DateTime?> loadLowRamHintLastShown() async {
    final prefs = await SharedPreferences.getInstance();
    final ms = prefs.getInt(lowRamHintLastShownKey);
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  @override
  Future<void> saveLowRamHintLastShown(DateTime value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(lowRamHintLastShownKey, value.millisecondsSinceEpoch);
  }

  @override
  Future<String?> loadColorTheme() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_colorThemeKey);
  }

  @override
  Future<void> saveColorTheme(String theme) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_colorThemeKey, theme);
  }

  @override
  Future<String?> loadMainLibraryName() async {
    final prefs = await SharedPreferences.getInstance();
    final name = prefs.getString(mainLibraryNameKey)?.trim();
    return name == null || name.isEmpty ? null : name;
  }

  @override
  Future<void> saveMainLibraryName(String name) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(mainLibraryNameKey, name.trim());
  }

  @override
  Future<List<int>> loadLibraryCategoryOrder() async {
    final prefs = await SharedPreferences.getInstance();
    return _decodeIntList(prefs.getString(libraryCategoryOrderKey));
  }

  @override
  Future<void> saveLibraryCategoryOrder(List<int> ids) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(libraryCategoryOrderKey, jsonEncode(ids));
  }

  @override
  Future<bool?> loadPureBlack() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(pureBlackKey);
  }

  @override
  Future<void> savePureBlack(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(pureBlackKey, value);
  }

  @override
  Future<int?> loadAutoCropWhiteThreshold() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_autoCropWhiteThresholdKey);
  }

  @override
  Future<void> saveAutoCropWhiteThreshold(int value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_autoCropWhiteThresholdKey, value);
  }

  @override
  Future<String?> loadOcrServerUrl() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_ocrServerUrlKey);
  }

  @override
  Future<void> saveOcrServerUrl(String url) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_ocrServerUrlKey, url);
  }

  @override
  Future<bool?> loadOcrServerAllowSelfSigned() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_ocrServerAllowSelfSignedKey);
  }

  @override
  Future<void> saveOcrServerAllowSelfSigned(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_ocrServerAllowSelfSignedKey, value);
  }
}

List<int> _decodeIntList(String? json) {
  if (json == null || json.isEmpty) return const [];
  try {
    final decoded = jsonDecode(json);
    if (decoded is List) {
      return decoded.whereType<num>().map((value) => value.toInt()).toList();
    }
  } on FormatException {
    // Ignore malformed preference data and fall back to the default order.
  }
  return const [];
}
