# ReVooks Linux WebView

This is a local compatibility fork of the Apache-2.0 `flutter_inappwebview_linux` implementation. It provides the Linux implementation needed by ReVooks' existing EPUB viewer while keeping `flutter_inappwebview_platform_interface` on the stable 1.3 API used by the Android implementation.

The native backend uses WPE WebKit. Linux builds need GTK 3, epoxy, libsecret, wayland-server, libwpe, and either WPEPlatform or WPEBackend-FDO, in addition to Flutter's Linux build tools. See [WPE_BACKEND.md](WPE_BACKEND.md) for backend details and distribution setup.

The upstream implementation and its license are preserved in this package; ReVooks-specific changes are limited to compatibility with the stable platform interface.
