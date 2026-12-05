import 'dart:convert';

import 'package:mekuru/features/reader/data/models/reader_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

abstract class ReaderSettingsStorage {
  Future<ReaderSettings?> load();

  Future<void> save(ReaderSettings settings);

  Future<Map<int, ReaderPageFormat>> loadPageFormatOverrides() async =>
      const {};

  Future<void> savePageFormatOverrides(
    Map<int, ReaderPageFormat> overrides,
  ) async {}
}

class SharedPreferencesReaderSettingsStorage implements ReaderSettingsStorage {
  static const _fontSizeKey = 'reader.font_size';
  static const _fontFamilyKey = 'reader.font_family';
  static const _customFontKey = 'reader.custom_font';
  static const _horizontalPaddingKey = 'reader.horizontal_padding';
  static const _verticalPaddingKey = 'reader.vertical_padding';
  static const _lineSpacingKey = 'reader.line_spacing';
  static const _imageContrastKey = 'reader.image_contrast';
  static const _imageGammaKey = 'reader.image_gamma';
  static const _swipeSensitivityKey = 'reader.swipe_sensitivity';
  static const _mangaPageTurnEdgeZoneWidthKey =
      'reader.manga_page_turn_edge_zone_width';
  static const _colorModeKey = 'reader.color_mode';
  static const _keepScreenOnKey = 'reader.keep_screen_on';
  static const _sepiaIntensityKey = 'reader.sepia_intensity';
  static const _disableLinksKey = 'reader.disable_links';
  static const _expandEpubImagesKey = 'reader.expand_epub_images';
  static const _epubTwoPageSpreadKey = 'reader.epub_two_page_spread';
  static const _allowEpubScriptsKey = 'reader.allow_epub_scripts';
  static const _furiganaModeKey = 'reader.furigana_mode';
  static const _furiganaJlptLevelKey = 'reader.furigana_jlpt_level';
  static const _furiganaWanikaniMinStageKey =
      'reader.furigana_wanikani_min_stage';
  static const _splitVerticalTextKey = 'reader.split_vertical_text';
  static const _scrollViewKey = 'reader.scroll_view';
  static const _autoScrollKey = 'reader.auto_scroll';
  static const _mangaAutoScrollKey = 'reader.manga_auto_scroll';
  static const _epubAutoPageTurnKey = 'reader.epub_auto_page_turn';
  static const _mangaAutoPageTurnKey = 'reader.manga_auto_page_turn';
  static const _autoPageTurnIntervalSecondsKey =
      'reader.auto_page_turn_interval_seconds';
  static const _autoNextNovelChapterKey = 'reader.auto_next_novel_chapter';
  static const _brightnessKey = 'reader.brightness';
  static const _mangaViewModeKey = 'reader.manga_view_mode';
  static const _mangaReadingDirectionKey = 'reader.manga_reading_direction';
  static const _mangaAutoCropKey = 'reader.manga_auto_crop';
  static const _mangaColorizeMonochromeKey = 'reader.manga_colorize_monochrome';
  static const _mangaLanczos3Key = 'reader.manga_lanczos3';
  static const _mangaTransparentLookupKey = 'reader.manga_transparent_lookup';
  static const _mangaDetectSpreadsKey = 'reader.manga_detect_spreads';
  static const _mangaSplitDoublePagesKey = 'reader.manga_split_double_pages';
  // Historical key: the toggle started as manga-only. Kept so users who
  // already turned it off stay off.
  static const _readerAnimationsKey = 'reader.manga_page_turn_animation';
  static const _pageTurnAnimationKey = 'reader.page_turn_animation';
  static const _seekPreviewKey = 'reader.seek_preview';
  static const _orientationKey = 'reader.orientation';
  static const _volumeKeyPageTurnKey = 'reader.volume_key_page_turn';
  static const _bluetoothPageTurnKey = 'reader.bluetooth_page_turn';
  static const _hideDictionaryUnavailableOnTapKey =
      'reader.hide_dictionary_unavailable_on_tap';
  static const _toolbarBelowProgressKey = 'reader.toolbar_below_progress';
  static const _pageFormatOverridesKey = 'reader.page_format_overrides';

  /// Every SharedPreferences key this storage reads or writes. The backup
  /// service derives its reader key list from this, so a key added here is
  /// automatically included in backups.
  static const List<String> allKeys = [
    _fontSizeKey,
    _fontFamilyKey,
    _customFontKey,
    _horizontalPaddingKey,
    _verticalPaddingKey,
    _lineSpacingKey,
    _imageContrastKey,
    _imageGammaKey,
    _swipeSensitivityKey,
    _mangaPageTurnEdgeZoneWidthKey,
    _colorModeKey,
    _keepScreenOnKey,
    _sepiaIntensityKey,
    _disableLinksKey,
    _expandEpubImagesKey,
    _epubTwoPageSpreadKey,
    _allowEpubScriptsKey,
    _furiganaModeKey,
    _furiganaJlptLevelKey,
    _furiganaWanikaniMinStageKey,
    _splitVerticalTextKey,
    _scrollViewKey,
    _autoScrollKey,
    _mangaAutoScrollKey,
    _epubAutoPageTurnKey,
    _mangaAutoPageTurnKey,
    _autoPageTurnIntervalSecondsKey,
    _autoNextNovelChapterKey,
    _brightnessKey,
    _mangaViewModeKey,
    _mangaReadingDirectionKey,
    _mangaAutoCropKey,
    _mangaColorizeMonochromeKey,
    _mangaLanczos3Key,
    _mangaTransparentLookupKey,
    _mangaDetectSpreadsKey,
    _mangaSplitDoublePagesKey,
    _readerAnimationsKey,
    _pageTurnAnimationKey,
    _seekPreviewKey,
    _orientationKey,
    _volumeKeyPageTurnKey,
    _bluetoothPageTurnKey,
    _hideDictionaryUnavailableOnTapKey,
    _toolbarBelowProgressKey,
    _pageFormatOverridesKey,
  ];

  @override
  Future<ReaderSettings?> load() async {
    final prefs = await SharedPreferences.getInstance();
    final hasSavedSettings = allKeys.any(prefs.containsKey);

    if (!hasSavedSettings) {
      return null;
    }

    return ReaderSettings(
      fontSize: prefs.getDouble(_fontSizeKey) ?? 18,
      fontFamily: readerFontFamilyFromString(prefs.getString(_fontFamilyKey)),
      customFontFile: prefs.getString(_customFontKey),
      // verticalText and readingDirection are per-book settings stored in the
      // Books table — not loaded from global preferences. Use class defaults.
      horizontalPadding: prefs.getInt(_horizontalPaddingKey) ?? 28,
      verticalPadding: prefs.getInt(_verticalPaddingKey) ?? 28,
      lineSpacing: (prefs.getDouble(_lineSpacingKey) ?? 1.0)
          .clamp(0.7, 2.0)
          .toDouble(),
      imageContrast: (prefs.getDouble(_imageContrastKey) ?? 1.0)
          .clamp(0.5, 1.8)
          .toDouble(),
      imageGamma: (prefs.getDouble(_imageGammaKey) ?? 1.0)
          .clamp(0.5, 2.0)
          .toDouble(),
      swipeSensitivity: prefs.getDouble(_swipeSensitivityKey) ?? 0.05,
      mangaPageTurnEdgeZoneWidthFraction:
          clampMangaPageTurnEdgeZoneWidthFraction(
            prefs.getDouble(_mangaPageTurnEdgeZoneWidthKey) ??
                kDefaultMangaPageTurnEdgeZoneWidthFraction,
          ),
      colorMode: colorModeFromString(prefs.getString(_colorModeKey)),
      keepScreenOn: prefs.getBool(_keepScreenOnKey) ?? false,
      sepiaIntensity: prefs.getDouble(_sepiaIntensityKey) ?? 0.5,
      disableLinks: prefs.getBool(_disableLinksKey) ?? false,
      expandEpubImages: prefs.getBool(_expandEpubImagesKey) ?? true,
      epubTwoPageSpread: prefs.getBool(_epubTwoPageSpreadKey) ?? false,
      allowEpubScripts: prefs.getBool(_allowEpubScriptsKey) ?? false,
      furiganaMode: furiganaModeFromString(prefs.getString(_furiganaModeKey)),
      furiganaJlptLevel: (prefs.getInt(_furiganaJlptLevelKey) ?? 3).clamp(1, 5),
      furiganaWanikaniMinStage:
          (prefs.getInt(_furiganaWanikaniMinStageKey) ?? 9).clamp(1, 9),
      splitVerticalText: prefs.getBool(_splitVerticalTextKey) ?? false,
      scrollView: prefs.getBool(_scrollViewKey) ?? false,
      autoScroll:
          (prefs.getBool(_autoScrollKey) ?? false) &&
          (prefs.getBool(_scrollViewKey) ?? false),
      mangaAutoScroll: prefs.getBool(_mangaAutoScrollKey) ?? false,
      epubAutoPageTurn: prefs.getBool(_epubAutoPageTurnKey) ?? false,
      mangaAutoPageTurn: prefs.getBool(_mangaAutoPageTurnKey) ?? false,
      autoPageTurnIntervalSeconds:
          (prefs.getInt(_autoPageTurnIntervalSecondsKey) ?? 5).clamp(1, 60),
      autoNextNovelChapter: prefs.getBool(_autoNextNovelChapterKey) ?? true,
      brightness: prefs.getDouble(_brightnessKey),
      mangaViewMode: mangaViewModeFromString(
        prefs.getString(_mangaViewModeKey),
      ),
      mangaReadingDirection: readerDirectionFromString(
        prefs.getString(_mangaReadingDirectionKey),
      ),
      mangaAutoCrop: prefs.getBool(_mangaAutoCropKey) ?? false,
      mangaColorizeMonochrome:
          prefs.getBool(_mangaColorizeMonochromeKey) ?? false,
      mangaLanczos3: prefs.getBool(_mangaLanczos3Key) ?? false,
      mangaTransparentLookup: prefs.getBool(_mangaTransparentLookupKey) ?? true,
      mangaDetectSpreads: prefs.getBool(_mangaDetectSpreadsKey) ?? true,
      mangaSplitDoublePages: prefs.getBool(_mangaSplitDoublePagesKey) ?? false,
      readerAnimations: prefs.getBool(_readerAnimationsKey) ?? true,
      pageTurnAnimation: pageTurnAnimationFromString(
        prefs.getString(_pageTurnAnimationKey),
      ),
      seekPreview: prefs.getBool(_seekPreviewKey) ?? true,
      orientation: readerOrientationFromString(
        prefs.getString(_orientationKey),
      ),
      // `downNext` was the old implicit default and was persisted whenever
      // any unrelated reader setting changed. Treat it as unset on upgrade;
      // a deliberate new choice is saved again from the setting control.
      volumeKeyPageTurn: switch (prefs.getString(_volumeKeyPageTurnKey)) {
        null || 'downNext' => VolumeKeyPageTurn.off,
        final value => volumeKeyPageTurnFromString(value),
      },
      bluetoothPageTurn: prefs.getBool(_bluetoothPageTurnKey) ?? false,
      hideDictionaryUnavailableOnTap:
          prefs.getBool(_hideDictionaryUnavailableOnTapKey) ?? true,
      toolbarBelowProgress: prefs.getBool(_toolbarBelowProgressKey) ?? false,
    );
  }

  @override
  Future<void> save(ReaderSettings settings) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_fontSizeKey, settings.fontSize);
    await prefs.setString(_fontFamilyKey, settings.fontFamily.storageValue);
    final customFontFile = settings.customFontFile;
    if (customFontFile == null) {
      await prefs.remove(_customFontKey);
    } else {
      await prefs.setString(_customFontKey, customFontFile);
    }
    // verticalText and readingDirection are per-book — not saved globally.
    await prefs.setInt(_horizontalPaddingKey, settings.horizontalPadding);
    await prefs.setInt(_verticalPaddingKey, settings.verticalPadding);
    await prefs.setDouble(_lineSpacingKey, settings.lineSpacing);
    await prefs.setDouble(_imageContrastKey, settings.imageContrast);
    await prefs.setDouble(_imageGammaKey, settings.imageGamma);
    await prefs.setDouble(_swipeSensitivityKey, settings.swipeSensitivity);
    await prefs.setDouble(
      _mangaPageTurnEdgeZoneWidthKey,
      settings.mangaPageTurnEdgeZoneWidthFraction,
    );
    await prefs.setString(_colorModeKey, settings.colorMode.storageValue);
    await prefs.setBool(_keepScreenOnKey, settings.keepScreenOn);
    await prefs.setDouble(_sepiaIntensityKey, settings.sepiaIntensity);
    await prefs.setBool(_disableLinksKey, settings.disableLinks);
    await prefs.setBool(_expandEpubImagesKey, settings.expandEpubImages);
    await prefs.setBool(_epubTwoPageSpreadKey, settings.epubTwoPageSpread);
    await prefs.setBool(_allowEpubScriptsKey, settings.allowEpubScripts);
    await prefs.setString(_furiganaModeKey, settings.furiganaMode.storageValue);
    await prefs.setInt(_furiganaJlptLevelKey, settings.furiganaJlptLevel);
    await prefs.setInt(
      _furiganaWanikaniMinStageKey,
      settings.furiganaWanikaniMinStage,
    );
    await prefs.setBool(_splitVerticalTextKey, settings.splitVerticalText);
    await prefs.setBool(_scrollViewKey, settings.scrollView);
    await prefs.setBool(_autoScrollKey, settings.autoScroll);
    await prefs.setBool(_mangaAutoScrollKey, settings.mangaAutoScroll);
    await prefs.setBool(_epubAutoPageTurnKey, settings.epubAutoPageTurn);
    await prefs.setBool(_mangaAutoPageTurnKey, settings.mangaAutoPageTurn);
    await prefs.setInt(
      _autoPageTurnIntervalSecondsKey,
      settings.autoPageTurnIntervalSeconds,
    );
    await prefs.setBool(
      _autoNextNovelChapterKey,
      settings.autoNextNovelChapter,
    );
    await prefs.setString(
      _mangaViewModeKey,
      settings.mangaViewMode.storageValue,
    );
    await prefs.setString(
      _mangaReadingDirectionKey,
      settings.mangaReadingDirection.storageValue,
    );
    await prefs.setBool(_mangaAutoCropKey, settings.mangaAutoCrop);
    await prefs.setBool(
      _mangaColorizeMonochromeKey,
      settings.mangaColorizeMonochrome,
    );
    await prefs.setBool(_mangaLanczos3Key, settings.mangaLanczos3);
    await prefs.setBool(
      _mangaTransparentLookupKey,
      settings.mangaTransparentLookup,
    );
    await prefs.setBool(_mangaDetectSpreadsKey, settings.mangaDetectSpreads);
    await prefs.setBool(
      _mangaSplitDoublePagesKey,
      settings.mangaSplitDoublePages,
    );
    await prefs.setBool(_readerAnimationsKey, settings.readerAnimations);
    await prefs.setString(
      _pageTurnAnimationKey,
      settings.pageTurnAnimation.name,
    );
    await prefs.setBool(_seekPreviewKey, settings.seekPreview);
    await prefs.setString(_orientationKey, settings.orientation.name);
    await prefs.setString(
      _volumeKeyPageTurnKey,
      settings.volumeKeyPageTurn.storageValue,
    );
    await prefs.setBool(_bluetoothPageTurnKey, settings.bluetoothPageTurn);
    await prefs.setBool(
      _hideDictionaryUnavailableOnTapKey,
      settings.hideDictionaryUnavailableOnTap,
    );
    await prefs.setBool(
      _toolbarBelowProgressKey,
      settings.toolbarBelowProgress,
    );
    // An absent key means "follow the system brightness".
    final brightness = settings.brightness;
    if (brightness == null) {
      await prefs.remove(_brightnessKey);
    } else {
      await prefs.setDouble(_brightnessKey, brightness);
    }
  }

  @override
  Future<Map<int, ReaderPageFormat>> loadPageFormatOverrides() async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = prefs.getString(_pageFormatOverridesKey);
    if (encoded == null || encoded.isEmpty) return const {};
    try {
      final decoded = jsonDecode(encoded);
      if (decoded is! Map) return const {};
      final result = <int, ReaderPageFormat>{};
      for (final entry in decoded.entries) {
        final bookId = int.tryParse(entry.key.toString());
        if (bookId != null && bookId > 0) {
          result[bookId] = ReaderPageFormat.fromJson(entry.value);
        }
      }
      return result;
    } on FormatException {
      return const {};
    }
  }

  @override
  Future<void> savePageFormatOverrides(
    Map<int, ReaderPageFormat> overrides,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _pageFormatOverridesKey,
      jsonEncode({
        for (final entry in overrides.entries)
          entry.key.toString(): entry.value.toJson(),
      }),
    );
  }
}
