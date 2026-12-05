import 'package:flutter/material.dart';
import 'package:mekuru/l10n/generated/app_localizations.dart';

enum SettingsSearchDestination {
  settingsHome,
  language,
  startup,
  filesColumns,
  libraryColumns,
  theme,
  colorTheme,
  navigation,
  reading,
  backup,
  downloads,
  dictionary,
  serverSync,
  wanikani,
  anki,
  about,
}

class SettingsSearchEntry {
  const SettingsSearchEntry(
    this.title,
    this.section,
    this.keywords,
    this.destination,
    this.icon,
  );
  final String title;
  final String section;
  final String keywords;
  final SettingsSearchDestination destination;
  final IconData icon;
}

class SettingsSearchDelegate extends SearchDelegate<SettingsSearchEntry?> {
  SettingsSearchDelegate(this.l10n);
  final AppLocalizations l10n;

  List<SettingsSearchEntry> get entries => [
    SettingsSearchEntry(
      l10n.settingsAppLanguageTitle,
      l10n.settingsSectionGeneral,
      'language 言語 locale',
      SettingsSearchDestination.language,
      Icons.translate,
    ),
    SettingsSearchEntry(
      l10n.settingsStartupScreenTitle,
      l10n.settingsSectionGeneral,
      'startup home 起動',
      SettingsSearchDestination.startup,
      Icons.home_outlined,
    ),
    SettingsSearchEntry(
      l10n.settingsFilesColumnsTitle,
      l10n.settingsSectionGeneral,
      'files columns grid 列 ファイル',
      SettingsSearchDestination.filesColumns,
      Icons.view_module_outlined,
    ),
    SettingsSearchEntry(
      l10n.settingsLibraryColumnsTitle,
      l10n.settingsSectionAppearance,
      'library columns grid 本棚 列',
      SettingsSearchDestination.libraryColumns,
      Icons.grid_view_outlined,
    ),
    SettingsSearchEntry(
      l10n.settingsThemeTitle,
      l10n.settingsSectionAppearance,
      'theme dark light amoled テーマ',
      SettingsSearchDestination.theme,
      Icons.dark_mode_outlined,
    ),
    SettingsSearchEntry(
      l10n.settingsColorThemeTitle,
      l10n.settingsSectionAppearance,
      'accent color colour アクセント 色',
      SettingsSearchDestination.colorTheme,
      Icons.palette_outlined,
    ),
    SettingsSearchEntry(
      l10n.settingsAppIconTitle,
      l10n.settingsSectionAppearance,
      'app icon launcher original old アプリアイコン 元に戻す',
      SettingsSearchDestination.settingsHome,
      Icons.apps_outlined,
    ),
    SettingsSearchEntry(
      l10n.settingsNavBarTitle,
      l10n.settingsSectionGeneral,
      'navigation tabs order label floating blur ナビ タブ',
      SettingsSearchDestination.navigation,
      Icons.space_dashboard_outlined,
    ),
    SettingsSearchEntry(
      l10n.settingsReadingTitle,
      l10n.settingsSectionReading,
      'reader epub manga font margin line spacing 縦書き 余白',
      SettingsSearchDestination.reading,
      Icons.menu_book_outlined,
    ),
    SettingsSearchEntry(
      l10n.settingsLowRamModeTitle,
      l10n.settingsSectionGeneral,
      'memory performance low ram 低メモリ 軽量',
      SettingsSearchDestination.settingsHome,
      Icons.memory_outlined,
    ),
    SettingsSearchEntry(
      l10n.settingsPureBlackTitle,
      l10n.settingsSectionAppearance,
      'amoled black dark screen 黒',
      SettingsSearchDestination.settingsHome,
      Icons.contrast,
    ),
    SettingsSearchEntry(
      l10n.settingsLibraryCategoryHandlesTitle,
      l10n.settingsSectionAppearance,
      'library categories drag handle ライブラリ カテゴリー',
      SettingsSearchDestination.settingsHome,
      Icons.drag_indicator,
    ),
    SettingsSearchEntry(
      l10n.settingsHideContinueReadingTitle,
      l10n.settingsSectionAppearance,
      'continue reading hide 続きを読む 非表示',
      SettingsSearchDestination.settingsHome,
      Icons.visibility_off_outlined,
    ),
    SettingsSearchEntry(
      l10n.settingsKeepScreenOnTitle,
      l10n.settingsReadingTitle,
      'screen awake lock 画面 消灯',
      SettingsSearchDestination.reading,
      Icons.lightbulb_outline,
    ),
    SettingsSearchEntry(
      l10n.settingsFontSizeTitle,
      l10n.settingsReadingTitle,
      'font size text 字体 サイズ',
      SettingsSearchDestination.reading,
      Icons.text_fields,
    ),
    SettingsSearchEntry(
      l10n.settingsFontFamilyTitle,
      l10n.settingsReadingTitle,
      'font typeface 字体 フォント',
      SettingsSearchDestination.reading,
      Icons.font_download_outlined,
    ),
    SettingsSearchEntry(
      l10n.settingsColorModeTitle,
      l10n.settingsReadingTitle,
      'reader color sepia night 読書 色',
      SettingsSearchDestination.reading,
      Icons.color_lens_outlined,
    ),
    SettingsSearchEntry(
      l10n.readerLineSpacingTitle,
      l10n.settingsReadingTitle,
      'line spacing 行間',
      SettingsSearchDestination.reading,
      Icons.format_line_spacing,
    ),
    SettingsSearchEntry(
      l10n.settingsSwipeSensitivityTitle,
      l10n.settingsReadingTitle,
      'swipe gesture sensitivity スワイプ',
      SettingsSearchDestination.reading,
      Icons.swipe,
    ),
    SettingsSearchEntry(
      l10n.readerVerticalTextTitle,
      l10n.settingsReadingTitle,
      'vertical writing 縦書き',
      SettingsSearchDestination.reading,
      Icons.text_rotation_none,
    ),
    SettingsSearchEntry(
      l10n.readerSplitVerticalTextTitle,
      l10n.settingsReadingTitle,
      'vertical split 縦書き 分割',
      SettingsSearchDestination.reading,
      Icons.vertical_split,
    ),
    SettingsSearchEntry(
      l10n.readerDisableLinksTitle,
      l10n.settingsReadingTitle,
      'links disable links リンク',
      SettingsSearchDestination.reading,
      Icons.link_off,
    ),
    SettingsSearchEntry(
      l10n.readerExpandEpubImagesTitle,
      l10n.settingsReadingTitle,
      'epub image full page manga image',
      SettingsSearchDestination.reading,
      Icons.fit_screen,
    ),
    SettingsSearchEntry(
      l10n.readerVolumeKeysTitle,
      l10n.settingsReadingTitle,
      'volume 音量 button',
      SettingsSearchDestination.reading,
      Icons.volume_up_outlined,
    ),
    SettingsSearchEntry(
      l10n.readerBluetoothPageTurnTitle,
      l10n.settingsReadingTitle,
      'bluetooth earbud headset media remote イヤホン リモコン',
      SettingsSearchDestination.reading,
      Icons.bluetooth_audio,
    ),
    SettingsSearchEntry(
      l10n.readerSeekPreviewTitle,
      l10n.settingsReadingTitle,
      'seek preview thumbnail progress プレビュー 進捗',
      SettingsSearchDestination.reading,
      Icons.preview_outlined,
    ),
    SettingsSearchEntry(
      l10n.readerHideDictionaryUnavailableTitle,
      l10n.settingsReadingTitle,
      'dictionary unavailable no dictionary notice tap 辞書がない 通知 非表示',
      SettingsSearchDestination.reading,
      Icons.notifications_off_outlined,
    ),
    SettingsSearchEntry(
      l10n.readerToolbarBelowProgressTitle,
      l10n.settingsReadingTitle,
      'toolbar action bar below progress bottom 操作バー 進捗バー 下',
      SettingsSearchDestination.reading,
      Icons.vertical_align_bottom,
    ),
    SettingsSearchEntry(
      l10n.readerPageAnimationTitle,
      l10n.settingsReadingTitle,
      'animation fade slide ページ アニメーション',
      SettingsSearchDestination.reading,
      Icons.animation,
    ),
    SettingsSearchEntry(
      l10n.readerAutoPageTurnTitle,
      l10n.settingsReadingTitle,
      'automatic timer seconds 自動 めくり 秒',
      SettingsSearchDestination.reading,
      Icons.timer_outlined,
    ),
    SettingsSearchEntry(
      l10n.readerAutoScrollTitle,
      l10n.settingsReadingTitle,
      'scroll 自動 スクロール',
      SettingsSearchDestination.reading,
      Icons.swap_vert,
    ),
    SettingsSearchEntry(
      l10n.readerOrientationTitle,
      l10n.settingsReadingTitle,
      'orientation portrait landscape screen向き 画面',
      SettingsSearchDestination.reading,
      Icons.screen_rotation_outlined,
    ),
    SettingsSearchEntry(
      l10n.readerImageContrastTitle,
      l10n.settingsReadingTitle,
      'image contrast 画像 コントラスト',
      SettingsSearchDestination.reading,
      Icons.tonality,
    ),
    SettingsSearchEntry(
      l10n.readerImageGammaTitle,
      l10n.settingsReadingTitle,
      'gamma image 画像 ガンマ',
      SettingsSearchDestination.reading,
      Icons.tune,
    ),
    SettingsSearchEntry(
      l10n.settingsLookupFontSizeTitle,
      l10n.settingsSectionDictionary,
      'lookup font size dictionary 読み上げ 辞書',
      SettingsSearchDestination.settingsHome,
      Icons.search,
    ),
    SettingsSearchEntry(
      l10n.settingsSentenceTranslationTitle,
      l10n.settingsSectionDictionary,
      'sentence translation 翻訳',
      SettingsSearchDestination.settingsHome,
      Icons.translate,
    ),
    SettingsSearchEntry(
      l10n.settingsTranslationModelTitle,
      l10n.settingsSectionDictionary,
      'translation model machine 翻訳 モデル',
      SettingsSearchDestination.settingsHome,
      Icons.language,
    ),
    SettingsSearchEntry(
      l10n.settingsFilterRomanLetterEntriesTitle,
      l10n.settingsSectionDictionary,
      'roman letters filter dictionaries 辞書検索',
      SettingsSearchDestination.settingsHome,
      Icons.filter_alt_outlined,
    ),
    SettingsSearchEntry(
      l10n.settingsAutoFocusSearchTitle,
      l10n.settingsSectionDictionary,
      'autofocus search keyboard 自動検索',
      SettingsSearchDestination.settingsHome,
      Icons.keyboard,
    ),
    SettingsSearchEntry(
      l10n.freeBooksNovelRankingsSettingTitle,
      l10n.freeBooksTitle,
      'novel rankings daily search empty なろう カクヨム ランキング',
      SettingsSearchDestination.settingsHome,
      Icons.leaderboard_outlined,
    ),
    SettingsSearchEntry(
      l10n.settingsWhiteThresholdTitle,
      l10n.settingsReadingTitle,
      'white threshold crop 白 閾値',
      SettingsSearchDestination.reading,
      Icons.crop,
    ),
    SettingsSearchEntry(
      l10n.readerTtsTitle,
      l10n.settingsReadingTitle,
      'tts speech voice audio 読み上げ 音声',
      SettingsSearchDestination.reading,
      Icons.record_voice_over_outlined,
    ),
    SettingsSearchEntry(
      l10n.settingsBackupRestoreTitle,
      l10n.settingsSectionBackupRestore,
      'backup restore import export 自動 復元',
      SettingsSearchDestination.backup,
      Icons.backup_outlined,
    ),
    SettingsSearchEntry(
      l10n.downloadsTitle,
      l10n.settingsSectionDownloads,
      'models dictionaries download 翻訳 モデル 辞書',
      SettingsSearchDestination.downloads,
      Icons.download_outlined,
    ),
    SettingsSearchEntry(
      l10n.settingsSectionDictionary,
      l10n.settingsSectionDictionary,
      'dictionary dict 辞書',
      SettingsSearchDestination.dictionary,
      Icons.menu_book_outlined,
    ),
    SettingsSearchEntry(
      l10n.settingsServerSyncTitle,
      l10n.settingsSectionServerSync,
      'komga kavita server sync 同期 サーバー',
      SettingsSearchDestination.serverSync,
      Icons.sync,
    ),
    SettingsSearchEntry(
      l10n.readerFuriganaWanikani,
      l10n.settingsSectionVocabularyExport,
      'wanikani kanji sync 漢字',
      SettingsSearchDestination.wanikani,
      Icons.school_outlined,
    ),
    SettingsSearchEntry(
      l10n.settingsAnkiDroidIntegrationTitle(app: 'AnkiDroid'),
      l10n.settingsSectionVocabularyExport,
      'anki flashcards cards 単語カード',
      SettingsSearchDestination.anki,
      Icons.style_outlined,
    ),
    SettingsSearchEntry(
      l10n.settingsAboutMekuruTitle,
      l10n.settingsSectionAboutFeedback,
      'about version license privacy アプリ 情報',
      SettingsSearchDestination.about,
      Icons.info_outline,
    ),
    SettingsSearchEntry(
      l10n.settingsDocumentationTitle,
      l10n.settingsSectionAboutFeedback,
      'documentation help manual 説明 ヘルプ',
      SettingsSearchDestination.settingsHome,
      Icons.help_outline,
    ),
  ];

  @override
  String get searchFieldLabel => l10n.settingsSearchHint;

  @override
  List<Widget>? buildActions(BuildContext context) => [
    if (query.isNotEmpty)
      IconButton(
        tooltip: l10n.commonClear,
        icon: const Icon(Icons.clear),
        onPressed: () => query = '',
      ),
  ];

  @override
  Widget? buildLeading(BuildContext context) => IconButton(
    tooltip: l10n.commonBack,
    icon: const Icon(Icons.arrow_back),
    onPressed: () => close(context, null),
  );

  @override
  Widget buildResults(BuildContext context) => _buildList(context);

  @override
  Widget buildSuggestions(BuildContext context) => _buildList(context);

  Widget _buildList(BuildContext context) {
    final q = query.trim().toLowerCase();
    final results = entries
        .where(
          (entry) =>
              q.isEmpty ||
              '${entry.title} ${entry.section} ${entry.keywords}'
                  .toLowerCase()
                  .contains(q),
        )
        .toList(growable: false);
    if (results.isEmpty) {
      return Center(child: Text(l10n.settingsSearchNoResults));
    }
    return ListView.builder(
      itemCount: results.length,
      itemBuilder: (context, index) {
        final entry = results[index];
        return ListTile(
          leading: Icon(entry.icon),
          title: Text(entry.title),
          subtitle: Text(entry.section),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => close(context, entry),
        );
      },
    );
  }
}
