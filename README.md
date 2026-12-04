# ReVooks

[日本語版 README](README.ja.md)

ReVooks is an open-source reader and personal library for EPUB, text, manga, comics, and PDFs. The Android application ID is `io.kdroidwin.revooks`.

This project is a modified fork of [Mekuru](https://github.com/mostrowski123/mekuru). Existing upstream copyright notices are retained where applicable. ReVooks is an independent fork and is not an official Mekuru release.

## Reading

- Read local EPUB and TXT books with vertical or horizontal text, reading direction, pagination or scrolling, chapter navigation, bookmarks, highlights, and saved reading positions.
- EPUB settings include two-page spreads for wide screens, pinch zoom for images, image expansion, and a bubble magnifier for text inside illustrations. The EPUB magnifier runs OCR locally: Apple Vision on iOS or the optional on-device OCR model on Android.
- Read manga, image folders, CBZ/ZIP, CBR/RAR, CB7/7z, LHA/LZH, and PDFs. Manga viewing includes single-page, two-page spread and scrolling modes, page splitting, Lanczos3 resampling, monochrome colorization, and a bubble magnifier.
- OCR and translation models are optional downloads. They are not bundled in the APK. On-device OCR keeps page images on the device; user-configured external services may handle their own data under their own policies.
- You can enjoy reading it in traditional Japanese vertical text layout, just like a printed novel.

## Library and files

- Organize books into multiple named libraries, collections, and user tags. Search the library by title and tag, reorder books, and move selected books between libraries.
- The **Files** tab browses device storage in a bookshelf-style view. It can open supported folders and archives and add supported books to a library. Linked-folder registration records a location instead of importing another copy where the format supports direct reading; the original files must remain available at that location.
- Covers and thumbnails are taken from EPUB metadata, archive contents, or images in a folder when available.
- Browse and read public works from Aozora Bunko, Tadoku, Narou (Shōsetsuka ni Narō), and Kakuyomu. Narou and Kakuyomu chapters open in ReVooks' reader rather than a WebView, and downloaded works can be added to the library.
- Connect to self-hosted Komga or Kavita servers to browse libraries and synchronize supported reading progress. Credentials are stored separately from portable backups.

## Dictionaries and language tools

- Import Yomitan-compatible dictionaries and search them from the reader. Optional dictionary packs and language models can be downloaded on demand.
- Look up words, save vocabulary, and use the available translation and OCR tools. Large models are fetched only when selected for use; they are not included in the release APK.

## Backup and restore

- **Data backup** exports library records, reading positions, bookmarks, highlights, collections, tags, settings, and other app state. It is suitable for moving app data, not for copying the original files of linked books.
- **Full backup** also stores ReVooks-managed book files, manga page data, linked manga pages, linked-book custom covers, user fonts, and installed UniDic-lite data. Restore rewrites app storage paths for the destination device.
- Files that remain in a user-selected external folder are not copied into a full backup, except linked manga pages and linked-book custom covers. Keep those original folders available or back them up separately. Downloadable OCR and translation models, server passwords/API keys, and other credentials are not embedded in backups.
- Full restore replaces ReVooks data on the destination device. It does not modify files outside the app.

## Privacy

Library records, reading positions, and settings are kept locally unless a user chooses a connected service. Catalog search and downloads contact the selected catalog. Komga/Kavita synchronization contacts the configured server. ReVooks does not include advertising trackers or telemetry collection.

## Build

Install Flutter and the Android SDK, then run:

```sh
flutter pub get
flutter build apk --release --flavor play --target-platform android-arm64
```

Release signing files and local SDK paths are intentionally excluded from this repository. Configure your own signing credentials before producing a signed release APK.

## License and source

ReVooks is distributed under the GNU Affero General Public License v3.0. See [LICENSE](LICENSE). This repository contains the corresponding source for this fork, including local plugin packages, native Android/iOS code, reader assets, and build configuration. Private signing keys and local machine configuration are excluded.

If you run a modified version as a network service, AGPL-3.0 requires offering its corresponding source to users of that service. The license text describes the conditions for distributing modified binaries and source.

Third-party and data attributions are retained in the app's Open Source Licenses screen and in license files included with relevant packages and assets.
