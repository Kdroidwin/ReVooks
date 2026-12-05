import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mekuru/features/reader/data/models/book_reading_config.dart';
import 'package:mekuru/features/reader/data/models/reader_settings.dart';
import 'package:mekuru/features/reader/presentation/providers/reader_providers.dart';
import 'package:mekuru/features/reader/presentation/providers/user_font_providers.dart';
import 'package:mekuru/features/reader/presentation/widgets/reader_settings/reader_font_picker.dart';
import 'package:mekuru/features/reader/presentation/widgets/reader_settings/lookup_font_size_row.dart';
import 'package:mekuru/features/reader/presentation/widgets/reader_settings/reader_brightness_row.dart';
import 'package:mekuru/features/reader/presentation/widgets/reader_settings/reader_setting_segments.dart';
import 'package:mekuru/features/reader/presentation/widgets/reader_settings/reader_settings_sheet_scaffold.dart';
import 'package:mekuru/features/wanikani/presentation/widgets/wanikani_furigana_row.dart';
import 'package:mekuru/l10n/l10n.dart';
import 'package:mekuru/l10n/generated/app_localizations.dart';
import 'package:mekuru/shared/widgets/settings/settings_rows.dart';

/// Quick-settings sheet for the EPUB reader, grouped into "This book"
/// (per-book overrides), "Display", and "Behavior" sections.
class EpubReaderSettingsSheet extends ConsumerWidget {
  const EpubReaderSettingsSheet({
    super.key,
    required this.bookLanguage,
    required this.ttsActive,
    this.isNativeNovel = false,
    this.onToggleTts,
    this.onOpenBubbleMagnifier,
    this.onOpenAllSettings,
  });

  /// The current book's language, used to gate vertical-text support.
  final String? bookLanguage;

  final ValueListenable<bool> ttsActive;
  final bool isNativeNovel;
  final VoidCallback? onToggleTts;
  final VoidCallback? onOpenBubbleMagnifier;

  final VoidCallback? onOpenAllSettings;

  /// Whether the current display diverges from the book's native default,
  /// as computed by `applyBookDefaults` when the book was opened.
  bool _isNonNativeDisplayMode(ReaderSettings settings, bool? nativeVertical) =>
      nativeVertical != null && settings.verticalText != nativeVertical;

  String _nonNativeDisplayWarning(
    BuildContext context,
    ReaderSettings settings,
  ) {
    final l10n = context.l10n;
    if (settings.verticalText) {
      return l10n.readerVerticalTextNonNativeWarning;
    }
    return l10n.readerHorizontalTextNonNativeWarning;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final settings = ref.watch(readerSettingsProvider);
    final notifier = ref.read(readerSettingsProvider.notifier);
    final supportsVerticalText = bookSupportsVerticalText(bookLanguage);

    return ReaderSettingsSheetScaffold(
      title: l10n.readerQuickSettings,
      onOpenAllSettings: onOpenAllSettings,
      allSettingsTooltip: l10n.readerAllSettingsTooltip,
      children: [
        // ── This book ──
        SettingsSectionHeader.sheet(title: l10n.readerThisBook),
        SettingsSwitchRow(
          icon: Icons.text_rotation_angledown,
          title: l10n.readerVerticalTextTitle,
          subtitle: supportsVerticalText
              ? null
              : l10n.readerVerticalTextUnavailable,
          value: settings.verticalText,
          onChanged: supportsVerticalText
              ? (value) {
                  notifier.setVerticalText(value);
                }
              : null,
        ),
        SettingsSwitchRow(
          icon: Icons.grid_on_outlined,
          title: l10n.readerPageFormatTitle,
          subtitle: l10n.readerPageFormatSubtitle,
          value: settings.pageFormatEnabled,
          onChanged: notifier.setPageFormatEnabled,
        ),
        if (settings.pageFormatEnabled) ...[
          SettingsSliderRow(
            label: l10n.readerPageFormatCharactersPerLine,
            valueLabel: '${settings.pageFormatCharactersPerLine}',
            value: settings.pageFormatCharactersPerLine.toDouble(),
            min: 10,
            max: 100,
            divisions: 90,
            onChanged: (value) =>
                notifier.setPageFormatCharactersPerLine(value.round()),
          ),
          SettingsSliderRow(
            label: l10n.readerPageFormatLinesPerPage,
            valueLabel: '${settings.pageFormatLinesPerPage}',
            value: settings.pageFormatLinesPerPage.toDouble(),
            min: 6,
            max: 60,
            divisions: 54,
            onChanged: (value) =>
                notifier.setPageFormatLinesPerPage(value.round()),
          ),
          SettingsSliderRow(
            label: l10n.readerPageFormatIndent,
            valueLabel: '${settings.pageFormatIndentCharacters}',
            value: settings.pageFormatIndentCharacters.toDouble(),
            min: 0,
            max: 4,
            divisions: 4,
            onChanged: (value) =>
                notifier.setPageFormatIndentCharacters(value.round()),
          ),
        ],
        if (_isNonNativeDisplayMode(
          settings,
          notifier.nativeVerticalTextForCurrentBook,
        ))
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.info_outline,
                  size: 16,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _nonNativeDisplayWarning(context, settings),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 8),
        SettingsSegmentedRow<ReaderDirection>(
          label: l10n.readerReadingDirectionTitle,
          segments: readerDirectionSegments(l10n),
          selected: settings.readingDirection,
          onSelected: (direction) {
            notifier.setReadingDirection(direction);
          },
        ),
        const SizedBox(height: 8),
        ListTile(
          key: const Key('reader-furigana-mode'),
          leading: Icon(furiganaModeIcon(settings.furiganaMode)),
          title: Text(l10n.readerFuriganaTitle),
          trailing: Text(
            furiganaModeLabel(l10n, settings.furiganaMode),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.primary,
            ),
          ),
          onTap: () => showSettingsOptionPickerSheet<FuriganaMode>(
            context: context,
            title: l10n.readerFuriganaTitle,
            values: FuriganaMode.values,
            selected: settings.furiganaMode,
            labelOf: (mode) => furiganaModeLabel(l10n, mode),
            iconOf: furiganaModeIcon,
            onSelected: (chosen) {
              notifier.setFuriganaMode(chosen);
            },
          ),
        ),
        if (settings.furiganaMode == FuriganaMode.aboveLevel) ...[
          const SizedBox(height: 8),
          SettingsSegmentedRow<int>(
            label: l10n.readerFuriganaJlptLevelTitle,
            segments: furiganaJlptLevelSegments(),
            selected: settings.furiganaJlptLevel,
            onSelected: (level) {
              notifier.setFuriganaJlptLevel(level);
            },
          ),
        ],
        if (settings.furiganaMode == FuriganaMode.wanikani) ...[
          const SizedBox(height: 8),
          const WanikaniFuriganaRow(),
        ],

        // ── Display ──
        SettingsSectionHeader.sheet(title: l10n.readerSettingsSectionDisplay),
        SettingsSliderRow(
          icon: Icons.text_fields,
          label: l10n.settingsFontSizeTitle,
          valueLabel: '${settings.fontSize.round()}',
          value: settings.fontSize,
          min: kMinReaderFontSize,
          max: kMaxReaderFontSize,
          divisions: kReaderFontSizeDivisions,
          onChanged: notifier.setFontSize,
        ),
        const SizedBox(height: 8),
        SettingsSliderRow(
          label: l10n.settingsHorizontalMarginValue(
            pixels: settings.horizontalPadding,
          ),
          value: settings.horizontalPadding.toDouble(),
          min: 0,
          max: 100,
          divisions: 100,
          onChanged: (value) => notifier.setHorizontalPadding(value.round()),
        ),
        SettingsSliderRow(
          label: l10n.settingsVerticalMarginValue(
            pixels: settings.verticalPadding,
          ),
          value: settings.verticalPadding.toDouble(),
          min: 0,
          max: 100,
          divisions: 100,
          onChanged: (value) => notifier.setVerticalPadding(value.round()),
        ),
        SettingsSliderRow(
          icon: Icons.format_line_spacing,
          label: l10n.readerLineSpacingTitle,
          valueLabel: '${settings.lineSpacing.toStringAsFixed(2)}×',
          value: settings.lineSpacing,
          min: 0.7,
          max: 2.0,
          divisions: 26,
          helperText: l10n.readerLineSpacingSubtitle,
          onChanged: notifier.setLineSpacing,
        ),
        const SizedBox(height: 8),
        ListTile(
          key: const Key('reader-font'),
          leading: const Icon(Icons.font_download_outlined),
          title: Text(l10n.settingsFontFamilyTitle),
          trailing: Text(
            readerFontChoiceLabel(
              l10n,
              settings,
              ref.watch(userFontsProvider).value ?? const [],
            ),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.primary,
            ),
          ),
          onTap: () => showReaderFontPicker(context),
        ),
        const SizedBox(height: 8),
        const LookupFontSizeRow(),
        const ReaderBrightnessRow(),
        const SizedBox(height: 8),
        SettingsSwitchRow(
          icon: Icons.high_quality_outlined,
          title: l10n.mangaLanczos3Title,
          subtitle: l10n.mangaLanczos3Subtitle,
          value: settings.mangaLanczos3,
          onChanged: notifier.setMangaLanczos3,
        ),
        SettingsSliderRow(
          icon: Icons.contrast,
          label: l10n.readerImageContrastTitle,
          valueLabel: settings.imageContrast.toStringAsFixed(2),
          value: settings.imageContrast,
          min: 0.5,
          max: 1.8,
          divisions: 26,
          onChanged: notifier.setImageContrast,
        ),
        SettingsSliderRow(
          icon: Icons.tonality_outlined,
          label: l10n.readerImageGammaTitle,
          valueLabel: settings.imageGamma.toStringAsFixed(2),
          value: settings.imageGamma,
          min: 0.5,
          max: 2.0,
          divisions: 30,
          onChanged: notifier.setImageGamma,
        ),
        const SizedBox(height: 8),
        SettingsSegmentedRow<ColorMode>(
          segments: colorModeSegments(l10n),
          selected: settings.colorMode,
          onSelected: (mode) {
            notifier.setColorMode(mode);
          },
        ),
        if (settings.colorMode == ColorMode.sepia) ...[
          const SizedBox(height: 12),
          SettingsSliderRow(
            value: settings.sepiaIntensity,
            min: 0.0,
            max: 1.0,
            leadingSliderIcon: Icons.coffee,
            trailingSliderIcon: Icons.local_fire_department,
            onChanged: notifier.setSepiaIntensity,
          ),
        ],

        // ── Behavior ──
        SettingsSectionHeader.sheet(title: l10n.readerSettingsSectionBehavior),
        if (onOpenBubbleMagnifier != null)
          ListTile(
            leading: const Icon(Icons.zoom_in_map),
            title: Text(l10n.readerEpubBubbleMagnifier),
            subtitle: Text(l10n.readerEpubBubbleMagnifierSubtitle),
            onTap: onOpenBubbleMagnifier,
          ),
        if (defaultTargetPlatform == TargetPlatform.android &&
            onToggleTts != null)
          ValueListenableBuilder<bool>(
            valueListenable: ttsActive,
            builder: (context, isSpeaking, _) => ListTile(
              leading: Icon(
                isSpeaking
                    ? Icons.stop_circle_outlined
                    : Icons.volume_up_outlined,
              ),
              title: Text(l10n.readerTtsTitle),
              subtitle: Text(
                isSpeaking ? l10n.readerTtsStop : l10n.readerTtsPlay,
              ),
              trailing: IconButton(
                tooltip: isSpeaking ? l10n.readerTtsStop : l10n.readerTtsPlay,
                onPressed: onToggleTts,
                icon: Icon(isSpeaking ? Icons.stop : Icons.play_arrow),
              ),
              onTap: onToggleTts,
            ),
          ),
        SettingsSwitchRow(
          icon: Icons.slow_motion_video,
          title: l10n.readerAutoScrollTitle,
          subtitle: l10n.readerAutoScrollSubtitle,
          value: settings.autoScroll,
          onChanged: notifier.setAutoScroll,
        ),
        SettingsSwitchRow(
          icon: Icons.skip_next_outlined,
          title: l10n.readerAutoPageTurnTitle,
          subtitle: l10n.readerAutoPageTurnSubtitle,
          value: settings.epubAutoPageTurn,
          onChanged: notifier.setEpubAutoPageTurn,
        ),
        if (isNativeNovel)
          SettingsSwitchRow(
            icon: Icons.auto_stories_outlined,
            title: l10n.readerAutoNextNovelChapterTitle,
            subtitle: l10n.readerAutoNextNovelChapterSubtitle,
            value: settings.autoNextNovelChapter,
            onChanged: notifier.setAutoNextNovelChapter,
          ),
        if (settings.epubAutoPageTurn)
          SettingsSliderRow(
            icon: Icons.timer_outlined,
            label: l10n.readerAutoPageTurnIntervalTitle,
            valueLabel: l10n.readerAutoPageTurnSeconds(
              seconds: settings.autoPageTurnIntervalSeconds,
            ),
            value: settings.autoPageTurnIntervalSeconds.toDouble(),
            min: 1,
            max: 60,
            divisions: 59,
            onChanged: (value) =>
                notifier.setAutoPageTurnIntervalSeconds(value.round()),
          ),
        SettingsSwitchRow(
          icon: Icons.image_search_outlined,
          title: l10n.readerSeekPreviewTitle,
          subtitle: l10n.readerSeekPreviewSubtitle,
          value: settings.seekPreview,
          onChanged: notifier.setSeekPreview,
        ),
        SettingsSwitchRow(
          icon: Icons.translate_outlined,
          title: l10n.readerHideDictionaryUnavailableTitle,
          subtitle: l10n.readerHideDictionaryUnavailableSubtitle,
          value: settings.hideDictionaryUnavailableOnTap,
          onChanged: notifier.setHideDictionaryUnavailableOnTap,
        ),
        SettingsSwitchRow(
          icon: Icons.vertical_align_bottom,
          title: l10n.readerToolbarBelowProgressTitle,
          subtitle: l10n.readerToolbarBelowProgressSubtitle,
          value: settings.toolbarBelowProgress,
          onChanged: notifier.setToolbarBelowProgress,
        ),
        ListTile(
          leading: const Icon(Icons.animation),
          title: Text(l10n.readerPageAnimationTitle),
          subtitle: Text(_pageAnimationLabel(l10n, settings.pageTurnAnimation)),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => showSettingsOptionPickerSheet<PageTurnAnimation>(
            context: context,
            title: l10n.readerPageAnimationTitle,
            values: PageTurnAnimation.values,
            selected: settings.pageTurnAnimation,
            labelOf: (animation) => _pageAnimationLabel(l10n, animation),
            onSelected: notifier.setPageTurnAnimation,
          ),
        ),
        ListTile(
          leading: const Icon(Icons.screen_rotation_outlined),
          title: Text(l10n.readerOrientationTitle),
          subtitle: Text(_orientationLabel(l10n, settings.orientation)),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => showSettingsOptionPickerSheet<ReaderOrientation>(
            context: context,
            title: l10n.readerOrientationTitle,
            values: ReaderOrientation.values,
            selected: settings.orientation,
            labelOf: (orientation) => _orientationLabel(l10n, orientation),
            onSelected: notifier.setReaderOrientation,
          ),
        ),
        SettingsSwitchRow(
          icon: Icons.swipe_outlined,
          title: l10n.readerScrollViewTitle,
          subtitle: l10n.readerScrollViewSubtitle,
          value: settings.scrollView,
          onChanged: (value) {
            notifier.setScrollView(value);
          },
        ),
        SettingsSwitchRow(
          icon: Icons.table_rows_outlined,
          title: l10n.readerSplitVerticalTextTitle,
          subtitle: l10n.readerSplitVerticalTextSubtitle,
          value: settings.splitVerticalText,
          // Split text only lays out pages; scroll view has none.
          onChanged: settings.verticalText && !settings.scrollView
              ? (value) {
                  notifier.setSplitVerticalText(value);
                }
              : null,
        ),
        SettingsSwitchRow(
          icon: Icons.link_off,
          title: l10n.readerDisableLinksTitle,
          subtitle: l10n.readerDisableLinksSubtitle,
          value: settings.disableLinks,
          onChanged: (value) {
            notifier.setDisableLinks(value);
          },
        ),
        SettingsSwitchRow(
          icon: Icons.image_outlined,
          title: l10n.readerExpandEpubImagesTitle,
          subtitle: l10n.readerExpandEpubImagesSubtitle,
          value: settings.expandEpubImages,
          onChanged: (value) {
            notifier.setExpandEpubImages(value);
          },
        ),
        SettingsSwitchRow(
          icon: Icons.chrome_reader_mode_outlined,
          title: l10n.readerEpubTwoPageSpreadTitle,
          subtitle: l10n.readerEpubTwoPageSpreadSubtitle,
          value: settings.epubTwoPageSpread,
          onChanged: settings.scrollView ? null : notifier.setEpubTwoPageSpread,
        ),
        SettingsSwitchRow(
          icon: Icons.code,
          title: l10n.readerAllowEpubScriptsTitle,
          subtitle: l10n.readerAllowEpubScriptsSubtitle,
          value: settings.allowEpubScripts,
          onChanged: notifier.setAllowEpubScripts,
        ),
        const SizedBox(height: 16),
      ],
    );
  }

  String _pageAnimationLabel(AppLocalizations l10n, PageTurnAnimation value) =>
      switch (value) {
        PageTurnAnimation.current => l10n.readerPageAnimationCurrent,
        PageTurnAnimation.fade => l10n.readerPageAnimationFade,
        PageTurnAnimation.slide => l10n.readerPageAnimationSlide,
      };

  String _orientationLabel(AppLocalizations l10n, ReaderOrientation value) =>
      switch (value) {
        ReaderOrientation.system => l10n.readerOrientationSystem,
        ReaderOrientation.portrait => l10n.readerOrientationPortrait,
        ReaderOrientation.landscape => l10n.readerOrientationLandscape,
      };
}
