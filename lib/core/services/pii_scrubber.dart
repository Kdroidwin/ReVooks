/// Redacts paths and book-like file names from local error summaries.
///
/// This is used only to keep error text short on-device. Diagnostics are not
/// uploaded.
final RegExp _uriPattern = RegExp(r'[a-zA-Z][a-zA-Z0-9+.-]*://\S+');
final RegExp _androidPathPattern = RegExp(
  r'''/(?:data/(?:user/\d+|data|app)|storage/[^/\s'"]+|sdcard|mnt/[^/\s'"]+)'''
  r'''(?:/[^'"\s\[\]:;,\n]*)?''',
);
final RegExp _genericPathPattern = RegExp(
  r'[\w.\-~+%:]*(?:[\\/][\w.\-~+%:]+)+[\\/]?',
);
final RegExp _bareFileNamePattern = RegExp(
  r'(?:[^\s<>]+ ){0,2}[^\s<>]+\.(?:'
  'epub|cbz|cbr|cbt|zip|rar|json|mekuru|csv|mokuro|txt|tar|gz|tgz|'
  'png|jpg|jpeg|webp|gif|avif|pdf|db|sqlite|apk|dic|bin'
  r')\b',
  caseSensitive: false,
);

String scrubPaths(String input) => input
    .replaceAll(_uriPattern, '<uri>')
    .replaceAll(_androidPathPattern, '<path>')
    .replaceAll(_genericPathPattern, '<path>')
    .replaceAll(_bareFileNamePattern, '<file>');
