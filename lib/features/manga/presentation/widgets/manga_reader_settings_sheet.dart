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
            builder:
                (_, shift, _) => SettingsSwitchRow(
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
          onChanged:
              ref
                  .read(readerSettingsProvider.notifier)
                  .setMangaSplitDoublePages,
        ),

        // ── Reading ──
        SettingsSectionHeader.sheet(title: l10n.mangaSettingsSectionReading),
        const MangaEdgeZoneRow(),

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
          onChanged:
              ref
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
}
