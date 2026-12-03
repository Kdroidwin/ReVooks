# ReVooks

ReVooks is an open-source EPUB, manga, PDF, and text reader for Android and iOS. The Android application ID is `io.kdroidwin.revooks`.

This project is a modified fork of [Mekuru](https://github.com/mostrowski123/mekuru). Existing upstream copyright notices are retained in source files and assets where applicable. ReVooks is an independent fork and is not an official Mekuru release.

## Features

- EPUB and TXT reading with vertical and horizontal writing, pagination, bookmarks, and per-book settings
- Local file browsing and library linking for supported books and archives
- Manga and image-folder reading, including ZIP/CBZ, RAR/CBR, 7z/CB7, and LZH/LHA
- Linked PDF reading, library collections, user tags, and search
- Aozora Bunko and Tadoku catalog browsing and downloads
- Offline dictionaries, on-device OCR, translation tools, and library backup/restore

Large optional language and OCR models are downloaded when their feature is first used. Reader libraries and settings are stored on the device. Online catalog and server features make requests directly to the service the user selects.

## Build

Install Flutter and the Android SDK, then run:

```sh
flutter pub get
flutter build apk --release --flavor play --target-platform android-arm64
```

Release signing files and local SDK paths are intentionally excluded from this repository. Configure your own signing credentials before producing a signed release APK.

## License and source

ReVooks is distributed under the GNU Affero General Public License v3.0. See [LICENSE](LICENSE). This repository contains the complete corresponding source for this fork, including local plugin packages, native Android/iOS code, bundled reader assets, and build configuration, with signing credentials and local machine configuration excluded.

If you run a modified version as a network service, AGPL-3.0 requires offering its corresponding source to users of that service. The license text describes the conditions for distributing modified binaries and source.

Third-party and data attributions are retained in the app's Open Source Licenses screen and in the license files included with the relevant packages and assets.
