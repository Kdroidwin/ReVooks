import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mekuru/features/manga/presentation/providers/manga_reader_providers.dart';
import 'package:mekuru/features/manga/presentation/widgets/manga_settings_rows.dart';
import 'package:mekuru/features/reader/data/models/reader_settings.dart';
import 'package:mekuru/features/reader/presentation/providers/reader_providers.dart';
import 'package:mekuru/features/reader/presentation/widgets/reader_settings/lookup_font_size_row.dart';
import 'package:mekuru/features/reader/presentation/widgets/reader_settings/reader_brightness_row.dart';
import 'package:mekuru/features/reader/presentation/widgets/reader_settings/reader_settings_sheet_scaffold.dart';
import 'package:mekuru/l10n/l10n.dart';
import 'package:mekuru/l10n/generated/app_localizations.dart';
import 'package:mekuru/shared/utils/haptics.dart';
import 'package:mekuru/shared/widgets/settings/settings_rows.dart';

/// Quick-settings sheet for the manga reader, grouped into "This book",
/// "Display", "Reading", "Image", and "Lookup" sections — mirroring the EPUB
/// sheet's structure and using the same shared row widgets.
class MangaReaderSettingsSheet extends ConsumerWidget {
  const MangaReaderSettingsSheet({
    super.key,
    required this.hasComputedAutoCrop,
    required this.onAutoCropToggled,
    required this.onAutoCropRerun,
    this.onOpenAllSettings,
    required this.bookDirection,
    required this.spreadShift,
  });

  /// Whether this book already has computed crop bounds (enables re-run).
  final bool hasComputedAutoCrop;

  /// Called with the new value when the Pro auto-crop switch is toggled;
  /// owns the crop-computation flow.
  final ValueChanged<bool> onAutoCropToggled;

  final VoidCallback onAutoCropRerun;

  final VoidCallback? onOpenAllSettings;

  /// This book's own page direction; see [MangaReadingDirectionRow].
  final ValueNotifier<ReaderDirection?> bookDirection;

  /// This book's "Shift pairs by one page", shown in Spread view only.
  final ValueNotifier<bool> spreadShift;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final settings = ref.watch(readerSettingsProvider);
    final debugOverlay = ref.watch(mangaDebugWordOverlayProvider);

    return ReaderSettingsSheetScaffold(
      title: l10n.mangaReaderSettingsTitle,
      onOpenAllSettings: onOpenAllSettings,
      allSettingsTooltip: l10n.readerAllSettingsTooltip,
      children: [
        // ── This book ──
        SettingsSectionHeader.sheet(title: l10n.readerThisBook),
        MangaReadingDirectionRow(bookDirection: bookDirection),
        if (settings.mangaViewMode == MangaViewMode.twoPageSpread)
          ValueListenableBuilder(
            valueListenable: spreadShift,
            builder: (_, shift, _) => SettingsSwitchRow(
              icon: Icons.swap_horiz,
              title: l10n.mangaShiftSpreadsTitle,
              subtitle: l10n.mangaShiftSpreadsSubtitle,
              value: shift,
              onChanged: (value) {
                spreadShift.value = value;
              },
            ),
          ),

        // ── Display ──
        SettingsSectionHeader.sheet(title: l10n.readerSettingsSectionDisplay),
        const ReaderBrightnessRow(),
        const SizedBox(height: 8),
        const MangaViewModeRow(),
        const MangaDetectSpreadsRow(),
        SettingsSwitchRow(
          icon: Icons.call_split,
          title: l10n.mangaSplitDoublePagesTitle,
          subtitle: l10n.mangaSplitDoublePagesSubtitle,
          value: settings.mangaSplitDoublePages,
          onChanged: ref
              .read(readerSettingsProvider.notifier)
              .setMangaSplitDoublePages,
        ),

        // ── Reading ──
        SettingsSectionHeader.sheet(title: l10n.mangaSettingsSectionReading),
        const MangaEdgeZoneRow(),
        SettingsSwitchRow(
          icon: Icons.slow_motion_video,
          title: l10n.readerAutoScrollTitle,
          subtitle: l10n.readerAutoScrollSubtitle,
          value: settings.mangaAutoScroll,
          onChanged: ref
              .read(readerSettingsProvider.notifier)
              .setMangaAutoScroll,
        ),
        SettingsSwitchRow(
          icon: Icons.skip_next_outlined,
          title: l10n.readerAutoPageTurnTitle,
          subtitle: l10n.readerAutoPageTurnSubtitle,
          value: settings.mangaAutoPageTurn,
          onChanged: ref
              .read(readerSettingsProvider.notifier)
              .setMangaAutoPageTurn,
        ),
        if (settings.mangaAutoPageTurn)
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
            onChanged: (value) => ref
                .read(readerSettingsProvider.notifier)
                .setAutoPageTurnIntervalSeconds(value.round()),
          ),
        SettingsSwitchRow(
          icon: Icons.image_search_outlined,
          title: l10n.readerSeekPreviewTitle,
          subtitle: l10n.readerSeekPreviewSubtitle,
          value: settings.seekPreview,
          onChanged: ref.read(readerSettingsProvider.notifier).setSeekPreview,
        ),
        SettingsSwitchRow(
          icon: Icons.translate_outlined,
          title: l10n.readerHideDictionaryUnavailableTitle,
          subtitle: l10n.readerHideDictionaryUnavailableSubtitle,
          value: settings.hideDictionaryUnavailableOnTap,
          onChanged: ref
              .read(readerSettingsProvider.notifier)
              .setHideDictionaryUnavailableOnTap,
        ),
        SettingsSwitchRow(
          icon: Icons.vertical_align_bottom,
          title: l10n.readerToolbarBelowProgressTitle,
          subtitle: l10n.readerToolbarBelowProgressSubtitle,
          value: settings.toolbarBelowProgress,
          onChanged: ref
              .read(readerSettingsProvider.notifier)
              .setToolbarBelowProgress,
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
            onSelected: ref
                .read(readerSettingsProvider.notifier)
                .setPageTurnAnimation,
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
            onSelected: ref
                .read(readerSettingsProvider.notifier)
                .setReaderOrientation,
          ),
        ),

        // ── Image ──
        SettingsSectionHeader.sheet(title: l10n.mangaSettingsSectionImage),
        SettingsSwitchRow(
          icon: Icons.crop,
          title: l10n.proFeatureAutoCropTitle,
          subtitle: l10n.mangaAutoCropSubtitle,
          value: settings.mangaAutoCrop,
          onChanged: (value) {
            onAutoCropToggled(value);
          },
        ),
        SettingsSwitchRow(
          icon: Icons.palette_outlined,
          title: l10n.mangaColorizeMonochromeTitle,
          subtitle: l10n.mangaColorizeMonochromeSubtitle,
          value: settings.mangaColorizeMonochrome,
          onChanged: ref
              .read(readerSettingsProvider.notifier)
              .setMangaColorizeMonochrome,
        ),
        SettingsSwitchRow(
          icon: Icons.high_quality_outlined,
          title: l10n.mangaLanczos3Title,
          subtitle: l10n.mangaLanczos3Subtitle,
          value: settings.mangaLanczos3,
          onChanged: ref.read(readerSettingsProvider.notifier).setMangaLanczos3,
        ),
        SettingsSliderRow(
          icon: Icons.contrast,
          label: l10n.readerImageContrastTitle,
          valueLabel: settings.imageContrast.toStringAsFixed(2),
          value: settings.imageContrast,
          min: 0.5,
          max: 1.8,
          divisions: 26,
          onChanged: ref.read(readerSettingsProvider.notifier).setImageContrast,
        ),
        SettingsSliderRow(
          icon: Icons.tonality_outlined,
          label: l10n.readerImageGammaTitle,
          valueLabel: settings.imageGamma.toStringAsFixed(2),
          value: settings.imageGamma,
          min: 0.5,
          max: 2.0,
          divisions: 30,
          onChanged: ref.read(readerSettingsProvider.notifier).setImageGamma,
        ),
        if (settings.mangaAutoCrop && hasComputedAutoCrop)
          ListTile(
            leading: const Icon(Icons.refresh),
            title: Text(l10n.mangaAutoCropRerunTitle),
            subtitle: Text(l10n.mangaAutoCropRerunSubtitle),
            onTap: () {
              AppHaptics.light();
              onAutoCropRerun();
            },
          ),

        // ── Lookup ──
        SettingsSectionHeader.sheet(title: l10n.mangaSettingsSectionLookup),
        const MangaTransparentLookupRow(),
        const LookupFontSizeRow(),
        SettingsSwitchRow(
          icon: Icons.grid_on,
          title: l10n.mangaDebugWordOverlayTitle,
          subtitle: l10n.mangaDebugWordOverlaySubtitle,
          value: debugOverlay,
          onChanged: (value) {
            ref.read(mangaDebugWordOverlayProvider.notifier).setEnabled(value);
          },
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
