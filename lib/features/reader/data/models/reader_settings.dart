enum ReaderDirection { ltr, rtl }

ReaderDirection readerDirectionFromString(String? value) {
  return switch (value) {
    'ltr' => ReaderDirection.ltr,
    'rtl' => ReaderDirection.rtl,
    _ => ReaderDirection.rtl,
  };
}

extension ReaderDirectionStorage on ReaderDirection {
  String get storageValue => name;
}

/// A manga book's own page direction: the one picked in the reader
/// ([override]), else the one its file declares (EPUB, PDF text, ComicInfo).
/// Null follows the global manga setting.
ReaderDirection? mangaBookDirection(String? override, String? declared) =>
    ReaderDirection.values.asNameMap()[override ?? declared];

enum ColorMode { normal, sepia, dark }

ColorMode colorModeFromString(String? value) {
  return switch (value) {
    'sepia' => ColorMode.sepia,
    'dark' => ColorMode.dark,
    _ => ColorMode.normal,
  };
}

extension ColorModeStorage on ColorMode {
  String get storageValue => name;
}

/// Typeface for EPUB text. [book] keeps the fonts the EPUB's own CSS asks
/// for; [custom] is a font the user added ([ReaderSettings.customFontFile]).
enum ReaderFontFamily { book, mincho, gothic, custom }

ReaderFontFamily readerFontFamilyFromString(String? value) {
  return switch (value) {
    'mincho' => ReaderFontFamily.mincho,
    'gothic' => ReaderFontFamily.gothic,
    'custom' => ReaderFontFamily.custom,
    _ => ReaderFontFamily.book,
  };
}

extension ReaderFontFamilyStorage on ReaderFontFamily {
  String get storageValue => name;
}

enum FuriganaMode { hide, book, all, aboveLevel, wanikani }

FuriganaMode furiganaModeFromString(String? value) {
  return switch (value) {
    'hide' => FuriganaMode.hide,
    'all' => FuriganaMode.all,
    'aboveLevel' => FuriganaMode.aboveLevel,
    'wanikani' => FuriganaMode.wanikani,
    // Deliberately no 'off' case: versions <= 1.25.x persisted 'off' (both
    // the global preference and per-book Books.furigana_mode overrides) as a
    // hide-everything default most users never chose. Letting 'off' fall
    // through to `book` retroactively converts those installs with no
    // migration. Do not add an 'off' case.
    _ => FuriganaMode.book,
  };
}

extension FuriganaModeStorage on FuriganaMode {
  String get storageValue => name;
}

/// Manga page layout modes.
enum MangaViewMode { singlePage, twoPageSpread, scroll }

MangaViewMode mangaViewModeFromString(String? value) {
  return switch (value) {
    'twoPageSpread' => MangaViewMode.twoPageSpread,
    'scroll' => MangaViewMode.scroll,
    _ => MangaViewMode.singlePage,
  };
}

extension MangaViewModeStorage on MangaViewMode {
  String get storageValue => name;
}

/// Transition applied when moving between reader pages. [current] preserves
/// the reader's existing native transition, so upgrades keep their familiar
/// page-turn feel.
enum PageTurnAnimation { current, fade, slide }

PageTurnAnimation pageTurnAnimationFromString(String? value) =>
    PageTurnAnimation.values.firstWhere(
      (animation) => animation.name == value,
      orElse: () => PageTurnAnimation.current,
    );

/// Orientation lock while a reader is open. [system] follows the device.
enum ReaderOrientation { system, portrait, landscape }

ReaderOrientation readerOrientationFromString(String? value) =>
    ReaderOrientation.values.firstWhere(
      (orientation) => orientation.name == value,
      orElse: () => ReaderOrientation.system,
    );

/// What the volume buttons do while a reader is open. Android only: iOS
/// doesn't let apps take over the volume buttons.
enum VolumeKeyPageTurn {
  off,

  /// Volume down turns to the next page, volume up to the previous one.
  downNext,
  upNext,
}

VolumeKeyPageTurn volumeKeyPageTurnFromString(String? value) {
  return switch (value) {
    'off' => VolumeKeyPageTurn.off,
    'upNext' => VolumeKeyPageTurn.upNext,
    _ => VolumeKeyPageTurn.off,
  };
}

extension VolumeKeyPageTurnStorage on VolumeKeyPageTurn {
  String get storageValue => name;
}

/// Default width fraction reserved for page-turn taps on each device edge in
/// the manga reader.
const double kDefaultMangaPageTurnEdgeZoneWidthFraction = 0.15;

/// EPUB text size range offered by the font size sliders, one stop per point.
const double kMinReaderFontSize = 12;
const double kMaxReaderFontSize = 48;
const int kReaderFontSizeDivisions =
    (kMaxReaderFontSize - kMinReaderFontSize) ~/ 1;

/// Minimum width fraction reserved for page-turn taps on each device edge in
/// the manga reader.
const double kMinMangaPageTurnEdgeZoneWidthFraction = 0.05;

/// Maximum width fraction reserved for page-turn taps on each device edge in
/// the manga reader.
const double kMaxMangaPageTurnEdgeZoneWidthFraction = 0.25;

double clampMangaPageTurnEdgeZoneWidthFraction(double value) {
  return value
      .clamp(
        kMinMangaPageTurnEdgeZoneWidthFraction,
        kMaxMangaPageTurnEdgeZoneWidthFraction,
      )
      .toDouble();
}

double mangaCenterTapZoneWidthFromEdgeZoneWidth(double edgeZoneWidthFraction) {
  final clampedEdgeZoneWidth = clampMangaPageTurnEdgeZoneWidthFraction(
    edgeZoneWidthFraction,
  );
  return 1.0 - (clampedEdgeZoneWidth * 2);
}

/// Text grid chosen for one book in the reader quick settings.
///
/// These values are deliberately kept separate from global reader settings:
/// different editions can specify different line lengths and page counts.
class ReaderPageFormat {
  final bool enabled;
  final int charactersPerLine;
  final int linesPerPage;
  final int indentCharacters;

  const ReaderPageFormat({
    this.enabled = false,
    this.charactersPerLine = 40,
    this.linesPerPage = 18,
    this.indentCharacters = 1,
  });

  factory ReaderPageFormat.fromJson(Object? value) {
    if (value is! Map) return const ReaderPageFormat();
    int readInt(String key, int fallback, int min, int max) {
      final raw = value[key];
      return raw is num ? raw.toInt().clamp(min, max).toInt() : fallback;
    }

    return ReaderPageFormat(
      enabled: value['enabled'] == true,
      charactersPerLine: readInt('charactersPerLine', 40, 10, 100),
      linesPerPage: readInt('linesPerPage', 18, 6, 60),
      indentCharacters: readInt('indentCharacters', 1, 0, 4),
    );
  }

  Map<String, Object> toJson() => {
    'enabled': enabled,
    'charactersPerLine': charactersPerLine,
    'linesPerPage': linesPerPage,
    'indentCharacters': indentCharacters,
  };
}

/// Reader display and interaction preferences.
class ReaderSettings {
  final double fontSize;
  final ReaderFontFamily fontFamily;

  /// File name in the fonts folder of the font the user added, used while
  /// [fontFamily] is [ReaderFontFamily.custom]. A name only: the folder
  /// moves with the app container on iOS.
  final String? customFontFile;

  final bool verticalText;

  /// When true, vertical text is laid out in two stacked blocks per page
  /// (top and bottom rows, like newspaper 段組) instead of full-height lines.
  /// Only takes effect while [verticalText] is enabled.
  final bool splitVerticalText;

  /// When true, EPUB chapters are one strip the reader slides through
  /// (sideways for vertical text, up and down for horizontal text) instead
  /// of turning pages. Global, like [splitVerticalText].
  final bool scrollView;

  /// Automatically scroll the EPUB strip at a gentle, fixed pace. Off by
  /// default; enabling it also switches the reader to scroll view.
  final bool autoScroll;

  /// Automatically scroll a manga's continuous page strip. Kept separately
  /// from [autoScroll] because manga and EPUB have independent view modes.
  final bool mangaAutoScroll;

  /// Periodically advance the EPUB reader by one page or one viewport.
  final bool epubAutoPageTurn;

  /// Periodically advance the manga reader by one page, spread, or viewport.
  final bool mangaAutoPageTurn;

  /// Delay between automatic page turns, in seconds.
  final int autoPageTurnIntervalSeconds;

  /// Move to the next episode when the reader advances past a web-novel
  /// chapter's last page.
  final bool autoNextNovelChapter;

  final ReaderDirection readingDirection;
  final int horizontalPadding;
  final int verticalPadding;

  /// EPUB text line-height scale. 1.0 preserves the publisher's spacing.
  final double lineSpacing;

  /// Contrast applied to manga pages and EPUB images. 1.0 is unchanged.
  final double imageContrast;

  /// Gamma applied to manga pages and EPUB images. 1.0 is unchanged.
  final double imageGamma;

  /// Swipe sensitivity as a fraction of screen dimension (0.01–0.20).
  /// Lower values require less finger movement to trigger a swipe.
  final double swipeSensitivity;

  /// Width fraction reserved for page-turn taps on each device edge in the
  /// manga reader.
  final double mangaPageTurnEdgeZoneWidthFraction;

  final ColorMode colorMode;
  final bool keepScreenOn;

  /// Sepia warmth level (0.0 = almost white, 1.0 = full sepia). Only used
  /// when [colorMode] is [ColorMode.sepia].
  final double sepiaIntensity;

  /// When true, hyperlinks in the EPUB are disabled — tapping linked text
  /// triggers a dictionary lookup instead of navigating. Links are always
  /// styled blue regardless of this setting.
  final bool disableLinks;

  /// Whether a small, single-image EPUB section fills the available page
  /// area instead of keeping the image at its source size.
  final bool expandEpubImages;

  /// Render two facing pages when the EPUB viewport is wide enough. Narrow
  /// phones remain single-page even while this option is enabled.
  final bool epubTwoPageSpread;

  /// Run JavaScript embedded in EPUB documents. Kept off by default because
  /// EPUB files are untrusted input; users can opt in for interactive books.
  final bool allowEpubScripts;

  /// Controls whether and how furigana is rendered above kanji in the reader.
  ///
  /// - [FuriganaMode.hide]: hide all furigana, including EPUB-authored ruby.
  /// - [FuriganaMode.book]: show EPUB-authored ruby only; never generate.
  /// - [FuriganaMode.all]: show EPUB-authored ruby and generate ruby (via
  ///   MeCab) for kanji that lack it.
  /// - [FuriganaMode.aboveLevel]: like [FuriganaMode.all], but only words
  ///   containing at least one kanji harder than [furiganaJlptLevel] are
  ///   annotated.
  /// - [FuriganaMode.wanikani]: like [FuriganaMode.all], but only words
  ///   containing at least one kanji the linked WaniKani account has not
  ///   reached [furiganaWanikaniMinStage] on are annotated.
  final FuriganaMode furiganaMode;

  /// JLPT threshold for [FuriganaMode.aboveLevel]: 5 (N5) … 1 (N1). Words
  /// whose kanji are all at or below this level render without generated
  /// furigana. Global — not per book.
  final int furiganaJlptLevel;

  /// WaniKani SRS-stage threshold for [FuriganaMode.wanikani]: a kanji counts
  /// as known once its assignment reaches this stage (1 Apprentice … 5 Guru,
  /// 7 Master, 8 Enlightened, 9 Burned). Global — not per book.
  final int furiganaWanikaniMinStage;

  /// Screen brightness override (0.0–1.0) applied while a reader is open.
  /// `null` means follow the system brightness.
  final double? brightness;

  /// Manga: page layout mode (single page, two-page spread, or scroll).
  final MangaViewMode mangaViewMode;

  /// Manga: reading direction for page turns and spread ordering.
  final ReaderDirection mangaReadingDirection;

  /// Manga: whether pages are cropped to their detected content bounds
  /// (Pro feature).
  final bool mangaAutoCrop;

  /// Manga: apply a four-tone palette to monochrome page images.
  final bool mangaColorizeMonochrome;

  /// Manga: use Lanczos3 resampling when drawing page images.
  final bool mangaLanczos3;

  /// Manga: whether the lookup sheet uses a transparent background.
  final bool mangaTransparentLookup;

  /// Manga: whether Spread view shows wide pages on their own. Off, only
  /// pages declared as double pages stand alone.
  final bool mangaDetectSpreads;

  /// Split wide manga pages at the center and read the two halves in order.
  final bool mangaSplitDoublePages;

  /// Legacy animation switch for the current page-turn behavior and lookup
  /// sheet. Explicit fade/slide page-turn choices can opt in independently.
  final bool readerAnimations;

  /// Visual effect used for page turns. [readerAnimations] remains the
  /// master switch for users who turned animations off on e-ink devices.
  final PageTurnAnimation pageTurnAnimation;

  /// Show a page thumbnail while the reader seek bar is being dragged.
  final bool seekPreview;

  /// Lock orientation for the lifetime of the reader route.
  final ReaderOrientation orientation;

  /// Whether and which way the volume buttons turn pages in both readers.
  final VolumeKeyPageTurn volumeKeyPageTurn;

  /// Whether Bluetooth media buttons turn pages while a reader is open.
  final bool bluetoothPageTurn;

  /// Hide the reader message shown when a word is tapped without a ready
  /// dictionary or tokenizer. Enabled by default to keep page taps quiet.
  final bool hideDictionaryUnavailableOnTap;

  /// Place the reader action toolbar below the page progress bar.
  final bool toolbarBelowProgress;

  /// Per-book text grid for reflowable EPUB and TXT books.
  final bool pageFormatEnabled;
  final int pageFormatCharactersPerLine;
  final int pageFormatLinesPerPage;
  final int pageFormatIndentCharacters;

  const ReaderSettings({
    this.fontSize = 18,
    this.fontFamily = ReaderFontFamily.book,
    this.customFontFile,
    this.verticalText = true,
    this.splitVerticalText = false,
    this.scrollView = false,
    this.autoScroll = false,
    this.mangaAutoScroll = false,
    this.epubAutoPageTurn = false,
    this.mangaAutoPageTurn = false,
    this.autoPageTurnIntervalSeconds = 5,
    this.autoNextNovelChapter = true,
    this.readingDirection = ReaderDirection.rtl,
    this.horizontalPadding = 28,
    this.verticalPadding = 28,
    this.lineSpacing = 1.0,
    this.imageContrast = 1.0,
    this.imageGamma = 1.0,
    this.swipeSensitivity = 0.05,
    this.mangaPageTurnEdgeZoneWidthFraction =
        kDefaultMangaPageTurnEdgeZoneWidthFraction,
    this.colorMode = ColorMode.normal,
    this.keepScreenOn = false,
    this.sepiaIntensity = 0.5,
    this.disableLinks = false,
    this.expandEpubImages = true,
    this.epubTwoPageSpread = false,
    this.allowEpubScripts = false,
    this.furiganaMode = FuriganaMode.book,
    this.furiganaJlptLevel = 3,
    this.furiganaWanikaniMinStage = 9,
    this.brightness,
    this.mangaViewMode = MangaViewMode.singlePage,
    this.mangaReadingDirection = ReaderDirection.rtl,
    this.mangaAutoCrop = false,
    this.mangaColorizeMonochrome = false,
    this.mangaLanczos3 = false,
    this.mangaTransparentLookup = true,
    this.mangaDetectSpreads = true,
    this.mangaSplitDoublePages = false,
    this.readerAnimations = true,
    this.pageTurnAnimation = PageTurnAnimation.current,
    this.seekPreview = true,
    this.orientation = ReaderOrientation.system,
    this.volumeKeyPageTurn = VolumeKeyPageTurn.off,
    this.bluetoothPageTurn = false,
    this.hideDictionaryUnavailableOnTap = true,
    this.toolbarBelowProgress = false,
    this.pageFormatEnabled = false,
    this.pageFormatCharactersPerLine = 40,
    this.pageFormatLinesPerPage = 18,
    this.pageFormatIndentCharacters = 1,
  });

  ReaderSettings copyWith({
    double? fontSize,
    ReaderFontFamily? fontFamily,
    String? customFontFile,
    bool clearCustomFontFile = false,
    bool? verticalText,
    bool? splitVerticalText,
    bool? scrollView,
    bool? autoScroll,
    bool? mangaAutoScroll,
    bool? epubAutoPageTurn,
    bool? mangaAutoPageTurn,
    int? autoPageTurnIntervalSeconds,
    bool? autoNextNovelChapter,
    ReaderDirection? readingDirection,
    int? horizontalPadding,
    int? verticalPadding,
    double? lineSpacing,
    double? imageContrast,
    double? imageGamma,
    double? swipeSensitivity,
    double? mangaPageTurnEdgeZoneWidthFraction,
    ColorMode? colorMode,
    bool? keepScreenOn,
    double? sepiaIntensity,
    bool? disableLinks,
    bool? expandEpubImages,
    bool? epubTwoPageSpread,
    bool? allowEpubScripts,
    FuriganaMode? furiganaMode,
    int? furiganaJlptLevel,
    int? furiganaWanikaniMinStage,
    double? brightness,
    bool clearBrightness = false,
    MangaViewMode? mangaViewMode,
    ReaderDirection? mangaReadingDirection,
    bool? mangaAutoCrop,
    bool? mangaColorizeMonochrome,
    bool? mangaLanczos3,
    bool? mangaTransparentLookup,
    bool? mangaDetectSpreads,
    bool? mangaSplitDoublePages,
    bool? readerAnimations,
    PageTurnAnimation? pageTurnAnimation,
    bool? seekPreview,
    ReaderOrientation? orientation,
    VolumeKeyPageTurn? volumeKeyPageTurn,
    bool? bluetoothPageTurn,
    bool? hideDictionaryUnavailableOnTap,
    bool? toolbarBelowProgress,
    bool? pageFormatEnabled,
    int? pageFormatCharactersPerLine,
    int? pageFormatLinesPerPage,
    int? pageFormatIndentCharacters,
  }) {
    return ReaderSettings(
      fontSize: fontSize ?? this.fontSize,
      fontFamily: fontFamily ?? this.fontFamily,
      customFontFile: clearCustomFontFile
          ? null
          : (customFontFile ?? this.customFontFile),
      verticalText: verticalText ?? this.verticalText,
      splitVerticalText: splitVerticalText ?? this.splitVerticalText,
      scrollView: scrollView ?? this.scrollView,
      autoScroll: autoScroll ?? this.autoScroll,
      mangaAutoScroll: mangaAutoScroll ?? this.mangaAutoScroll,
      epubAutoPageTurn: epubAutoPageTurn ?? this.epubAutoPageTurn,
      mangaAutoPageTurn: mangaAutoPageTurn ?? this.mangaAutoPageTurn,
      autoPageTurnIntervalSeconds:
          autoPageTurnIntervalSeconds ?? this.autoPageTurnIntervalSeconds,
      autoNextNovelChapter: autoNextNovelChapter ?? this.autoNextNovelChapter,
      readingDirection: readingDirection ?? this.readingDirection,
      horizontalPadding: horizontalPadding ?? this.horizontalPadding,
      verticalPadding: verticalPadding ?? this.verticalPadding,
      lineSpacing: lineSpacing ?? this.lineSpacing,
      imageContrast: imageContrast ?? this.imageContrast,
      imageGamma: imageGamma ?? this.imageGamma,
      swipeSensitivity: swipeSensitivity ?? this.swipeSensitivity,
      mangaPageTurnEdgeZoneWidthFraction:
          mangaPageTurnEdgeZoneWidthFraction ??
          this.mangaPageTurnEdgeZoneWidthFraction,
      colorMode: colorMode ?? this.colorMode,
      keepScreenOn: keepScreenOn ?? this.keepScreenOn,
      sepiaIntensity: sepiaIntensity ?? this.sepiaIntensity,
      disableLinks: disableLinks ?? this.disableLinks,
      expandEpubImages: expandEpubImages ?? this.expandEpubImages,
      epubTwoPageSpread: epubTwoPageSpread ?? this.epubTwoPageSpread,
      allowEpubScripts: allowEpubScripts ?? this.allowEpubScripts,
      furiganaMode: furiganaMode ?? this.furiganaMode,
      furiganaJlptLevel: furiganaJlptLevel ?? this.furiganaJlptLevel,
      furiganaWanikaniMinStage:
          furiganaWanikaniMinStage ?? this.furiganaWanikaniMinStage,
      brightness: clearBrightness ? null : (brightness ?? this.brightness),
      mangaViewMode: mangaViewMode ?? this.mangaViewMode,
      mangaReadingDirection:
          mangaReadingDirection ?? this.mangaReadingDirection,
      mangaAutoCrop: mangaAutoCrop ?? this.mangaAutoCrop,
      mangaColorizeMonochrome:
          mangaColorizeMonochrome ?? this.mangaColorizeMonochrome,
      mangaLanczos3: mangaLanczos3 ?? this.mangaLanczos3,
      mangaTransparentLookup:
          mangaTransparentLookup ?? this.mangaTransparentLookup,
      mangaDetectSpreads: mangaDetectSpreads ?? this.mangaDetectSpreads,
      mangaSplitDoublePages:
          mangaSplitDoublePages ?? this.mangaSplitDoublePages,
      readerAnimations: readerAnimations ?? this.readerAnimations,
      pageTurnAnimation: pageTurnAnimation ?? this.pageTurnAnimation,
      seekPreview: seekPreview ?? this.seekPreview,
      orientation: orientation ?? this.orientation,
      volumeKeyPageTurn: volumeKeyPageTurn ?? this.volumeKeyPageTurn,
      bluetoothPageTurn: bluetoothPageTurn ?? this.bluetoothPageTurn,
      hideDictionaryUnavailableOnTap:
          hideDictionaryUnavailableOnTap ?? this.hideDictionaryUnavailableOnTap,
      toolbarBelowProgress: toolbarBelowProgress ?? this.toolbarBelowProgress,
      pageFormatEnabled: pageFormatEnabled ?? this.pageFormatEnabled,
      pageFormatCharactersPerLine:
          pageFormatCharactersPerLine ?? this.pageFormatCharactersPerLine,
      pageFormatLinesPerPage:
          pageFormatLinesPerPage ?? this.pageFormatLinesPerPage,
      pageFormatIndentCharacters:
          pageFormatIndentCharacters ?? this.pageFormatIndentCharacters,
    );
  }
}
