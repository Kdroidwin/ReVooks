import 'dart:convert';

/// A persisted Android Storage Access Framework document reference.
///
/// The compact string lives in the existing books.file_path column so linked
/// EPUB/TXT books need no schema migration and no copied source file.
class SafBookReference {
  const SafBookReference({required this.treeUri, required this.relativePath});

  static const _prefix = 'mekuru-saf-book:v1:';

  final String treeUri;
  final String relativePath;

  String encode() =>
      '$_prefix${base64Url.encode(utf8.encode(jsonEncode({'tree': treeUri, 'path': relativePath}))).replaceAll('=', '')}';

  static SafBookReference? decode(String value) {
    if (!value.startsWith(_prefix)) return null;
    try {
      final encoded = value.substring(_prefix.length);
      final padded = encoded.padRight((encoded.length + 3) ~/ 4 * 4, '=');
      final json = jsonDecode(utf8.decode(base64Url.decode(padded)));
      if (json is! Map<String, dynamic> ||
          json['tree'] is! String ||
          json['path'] is! String) {
        return null;
      }
      return SafBookReference(
        treeUri: json['tree'] as String,
        relativePath: json['path'] as String,
      );
    } catch (_) {
      return null;
    }
  }
}

/// A direct shared-storage document pointer. It is used only when the user
/// has granted Android's all-files special access; it shares `books.file_path`
/// without requiring a database migration or copying the source document.
class ExternalBookReference {
  const ExternalBookReference({required this.path});

  static const _prefix = 'mekuru-file-book:v1:';

  final String path;

  String encode() =>
      '$_prefix${base64Url.encode(utf8.encode(path)).replaceAll('=', '')}';

  static ExternalBookReference? decode(String value) {
    if (!value.startsWith(_prefix)) return null;
    try {
      final encoded = value.substring(_prefix.length);
      final padded = encoded.padRight((encoded.length + 3) ~/ 4 * 4, '=');
      final path = utf8.decode(base64Url.decode(padded));
      if (!path.startsWith('/')) return null;
      return ExternalBookReference(path: path);
    } catch (_) {
      return null;
    }
  }
}
