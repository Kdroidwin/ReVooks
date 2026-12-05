import 'package:path/path.dart' as p;

/// Audio containers and codecs commonly used for audiobooks and spoken
/// chapters. Playback support is provided by the platform media player.
const audioBookExtensions = {
  '.mp3',
  '.m4a',
  '.m4b',
  '.aac',
  '.ogg',
  '.opus',
  '.wav',
  '.flac',
};

bool isAudioBookPath(String path) =>
    audioBookExtensions.contains(p.extension(path).toLowerCase());
