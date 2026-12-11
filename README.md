# ReVooks

[日本語版 README](README.ja.md)

ReVooks is an open-source reader and personal library for EPUB, text, manga, comics, and PDFs. The Android application ID is `io.kdroidwin.revooks`.

This project is a modified fork of [Mekuru](https://github.com/mostrowski123/mekuru). Existing upstream copyright notices are retained where applicable. ReVooks is an independent fork and is not an official Mekuru release.

## Reading

- Read reflowable EPUB 2 and EPUB 3, TXT, and DRM-free MOBI/PRC/AZW/AZW3/KF8 books up to 128 MB with vertical or horizontal text, reading direction, pagination or scrolling, chapter navigation, bookmarks, highlights, and saved reading positions. Kindle books are converted to a temporary EPUB for the existing reader; linked originals stay in place. DRM-encrypted files, KFX, Topaz, and Print Replica are not supported.
- Narou and Kakuyomu can automatically open the next episode at the end of the current one (on by default). Each episode starts its own page-progress bar at 0%.
- Set a book-specific characters-per-line count, lines-per-page count, and paragraph indent from quick settings. The text grid applies to reflowable EPUB and TXT books; fixed-layout pages keep their authored layout.
- Adjust typography and layout with font, line spacing, margins, furigana, scroll mode, and optional two-column vertical text. EPUB settings include two-page spreads for wide screens, image expansion, and pinch zoom. Pinching to zoom an EPUB temporarily captures the visible reader viewport in memory; it is not saved as a file and its image cache is evicted when the zoom view closes.
- The reader offers configurable page-turn transitions (current, fade, or slide), a seek-bar page preview, orientation lock, contrast and gamma controls, and optional auto-scroll or timed auto-turn for EPUB and manga. Timed page turns have an adjustable interval. Manga settings also include single-page, spread, and continuous-scroll layouts, page splitting, and an optional Lanczos3 resampling toggle.
- On Android, EPUB text can be read aloud with the device's built-in TextToSpeech engine. Available voices and languages depend on the speech engine installed on the device; ReVooks does not bundle an AI speech model.
- Read manga, image folders, CBZ/ZIP, CBR/RAR, CB7/7z, LHA/LZH, and PDFs. Manga viewing includes single-page, two-page spread and scrolling modes, page splitting, Lanczos3 resampling, monochrome colorization, and a bubble magnifier.
- The EPUB and manga bubble magnifiers recognize text in visible page images on-device. Text recognition is not applied to ordinary EPUB body text.
- Read linked audiobooks in MP3, M4A, M4B, AAC, OGG, Opus, WAV, or FLAC formats. Playback streams from the selected file location, saves the resume position, and supports seeking and 0.75×–2× playback speed.
- OCR and translation models are optional downloads. They are not bundled in the APK. On-device OCR keeps page images on the device; user-configured external services may handle their own data under their own policies.
- You can enjoy reading it in traditional Japanese vertical text layout, just like a printed novel.

## Library and files

- Organize books into multiple named libraries, collections, and user tags. Search the library by title and tag, reorder books, and move selected books between libraries.
- Switch libraries with horizontal swipes and reorder their tabs. Add a personal five-star rating and a comment to each book.
- The Android home-screen library widget shows up to four book covers and titles and opens the library when tapped.
- The **Files** tab browses device storage in a bookshelf-style view. It can open supported folders and archives and add supported books to a library. Linked-folder registration records a location instead of importing another copy where the format supports direct reading; the original files must remain available at that location.
- The Files tab caches directory details and small thumbnails for later visits; browsing and thumbnail generation do not copy the source books. Refresh a folder to scan it again. Its grid column count is configurable.
- Covers and thumbnails are taken from EPUB metadata, archive contents, or images in a folder when available. A folder of page images can be registered as one book.
- Browse and read public works from Aozora Bunko, Tadoku, Narou (Shōsetsuka ni Narō), and Kakuyomu. Narou and Kakuyomu chapters open in ReVooks' reader rather than a WebView, and downloaded works can be added to the library. When the novel search field is empty, daily rankings are shown by default; this can be turned off in settings.
- Connect to self-hosted Komga or Kavita servers to browse libraries and synchronize supported reading progress. Credentials are stored separately from portable backups.

## Navigation and personalization

- Search settings by name, choose which tabs appear and their order, and optionally hide navigation labels.
- Choose the screen or tab shown when the app starts, including the most recently read book.
- The bottom navigation can float above the content. Optional blur and contrast treatments make it visible over dark themes.
- Choose app accent colors and reader display themes, and customize the file-browser grid column count.

## Dictionaries and language tools

- Import Yomitan-compatible dictionaries and search them from the reader. Optional dictionary packs and language models can be downloaded on demand.
- Look up words, save vocabulary, and use the available translation and OCR tools. Large models are fetched only when selected for use; they are not included in the release APK.

## Backup and restore

- **Data backup** exports library records, reading positions, bookmarks, highlights, collections, tags, settings, and other app state. It is suitable for moving app data, not for copying the original files of linked books.
- **Full backup** also stores ReVooks-managed book files, manga page data, linked manga pages, linked-book custom covers, user fonts, and installed UniDic-lite data. Restore rewrites app storage paths for the destination device.
- Optional automatic schedules can create reading-data backups and full backups daily or weekly. Full backups use a destination folder selected by the user.
- Files that remain in a user-selected external folder are not copied into a full backup, except linked manga pages and linked-book custom covers. Keep those original folders available or back them up separately. Downloadable OCR and translation models, server passwords/API keys, and other credentials are not embedded in backups.
- Full restore replaces ReVooks data on the destination device. It does not modify files outside the app.

## Privacy

Library records, reading positions, and settings are kept locally unless a user chooses a connected service. Catalog search and downloads contact the selected catalog. Komga/Kavita synchronization contacts the configured server. ReVooks does not include advertising trackers or telemetry collection.

## Build

### Build a signed APK with GitHub Actions

The `Build Android APK` workflow creates an arm64 release APK signed with the repository's release key. It runs when Android/app source changes are pushed to `main` or `master`, and it can also be started manually:

1. In your fork, open **Actions** and enable workflows if GitHub prompts you.
2. Select **Build Android APK**, choose `main` (or `master`), and click **Run workflow**.
3. When the run succeeds, download the `ReVooks-arm64-release-…` artifact from its **Artifacts** section and unzip it.
4. Install `app-play-release.apk` on an arm64 Android device. This APK contains only arm64 native libraries. Allow installation from that file manager or browser if Android asks.

The repository must have these Actions secrets configured: `RELEASE_KEYSTORE_BASE64`, `RELEASE_KEYSTORE_PASSWORD`, `RELEASE_KEY_ALIAS`, and `RELEASE_KEY_PASSWORD`. They must identify the same keystore used to sign the installed release APK. Keep the keystore and passwords out of the source tree. Forks cannot access the upstream repository's secrets; configure a fork's own signing key, or its APK will not update an installation signed by the upstream key.

The separate `Publish Signed Release` workflow publishes a GitHub release and deploys to Google Play. It also requires `GOOGLE_PLAY_SERVICE_ACCOUNT_JSON` and should only be run by a maintainer.

### Build a Linux AppImage with GitHub Actions

The `Build Linux AppImage` workflow creates an x86_64 Linux AppImage when Linux app files change on `main` or `master`. You can also run it manually:

1. Open **Actions** in the repository and enable workflows if GitHub prompts you.
2. Select **Build Linux AppImage**, choose `main` (or `master`), and click **Run workflow**.
3. Download the `ReVooks-linux-x86_64-…` artifact from the completed run.
4. Make the downloaded `.AppImage` executable (`chmod +x ReVooks-2.0.0-linux-x86_64.AppImage`) and launch it.

The artifact targets x86_64 Linux and is built on Ubuntu 22.04 to keep a broad glibc baseline. The workflow builds the WPE WebKit 2.50.6 backend from the official release archive with checksum verification and GCC 12, then bundles the WebView worker processes and resources with the Flutter desktop app. The first Actions build can take longer because WebKit is built from source; later runs reuse the cached build. AppImage does not install the application into the system. If your distribution reports a FUSE error, install its FUSE 2 compatibility package or try `./ReVooks-2.0.0-linux-x86_64.AppImage --appimage-extract-and-run`.

### Build locally

Install Flutter and the Android SDK, then run:

```sh
flutter pub get
dart run build_runner build --delete-conflicting-outputs
flutter build apk --release --flavor play --target-platform android-arm64
```

The arm64-only APK is written to `build/app/outputs/flutter-apk/app-play-release.apk`. Set `RELEASE_KEYSTORE_PATH`, `RELEASE_KEYSTORE_PASSWORD`, `RELEASE_KEY_ALIAS`, and `RELEASE_KEY_PASSWORD` in the build environment. Release signing files and local SDK paths are intentionally excluded from this repository.

## License and source

ReVooks is distributed under the GNU Affero General Public License v3.0. See [LICENSE](LICENSE). This repository contains the corresponding source for this fork, including local plugin packages, native Android/iOS code, reader assets, and build configuration. Private signing keys and local machine configuration are excluded.

If you run a modified version as a network service, AGPL-3.0 requires offering its corresponding source to users of that service. The license text describes the conditions for distributing modified binaries and source.

Third-party and data attributions are retained in the app's Open Source Licenses screen and in license files included with relevant packages and assets.
