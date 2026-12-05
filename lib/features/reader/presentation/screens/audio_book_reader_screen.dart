import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:mekuru/core/database/database_provider.dart';
import 'package:mekuru/core/platform/android_saf_service.dart';
import 'package:mekuru/features/library/data/services/saf_book_reference.dart';
import 'package:mekuru/features/library/presentation/providers/library_providers.dart';
import 'package:mekuru/l10n/l10n.dart';

/// A small on-device player for linked audiobook files. The source file stays
/// where the user selected it; Android SAF URIs are passed directly to the
/// platform player.
class AudioBookReaderScreen extends ConsumerStatefulWidget {
  const AudioBookReaderScreen({super.key, required this.book});

  final Book book;

  @override
  ConsumerState<AudioBookReaderScreen> createState() =>
      _AudioBookReaderScreenState();
}

class _AudioBookReaderScreenState extends ConsumerState<AudioBookReaderScreen> {
  static const _nativePlayer = MethodChannel('revooks/audiobook_player');

  final bool _useNativePlayer = Platform.isAndroid;
  late final AudioPlayer _player;
  StreamSubscription<Duration>? _positionSubscription;
  StreamSubscription<Duration>? _durationSubscription;
  StreamSubscription<PlayerState>? _stateSubscription;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  PlayerState _state = PlayerState.stopped;
  String? _error;
  double _speed = 1;
  DateTime _lastProgressSave = DateTime.fromMillisecondsSinceEpoch(0);
  bool _saveInFlight = false;
  bool _positionKnown = false;

  @override
  void initState() {
    super.initState();
    if (_useNativePlayer) {
      _nativePlayer.setMethodCallHandler(_onNativePlayerEvent);
    } else {
      _player = AudioPlayer();
      _positionSubscription = _player.onPositionChanged.listen(_onPosition);
      _durationSubscription = _player.onDurationChanged.listen((duration) {
        if (!mounted) return;
        setState(() => _duration = duration);
      });
      _stateSubscription = _player.onPlayerStateChanged.listen((state) {
        if (!mounted) return;
        setState(() => _state = state);
        if (state == PlayerState.paused || state == PlayerState.completed) {
          unawaited(_saveProgress(force: true));
        }
      });
    }
    unawaited(_openBook());
  }

  Future<void> _onNativePlayerEvent(MethodCall call) async {
    if (!mounted) return;
    switch (call.method) {
      case 'position':
        _onPosition(Duration(milliseconds: (call.arguments as num).toInt()));
      case 'duration':
        setState(
          () => _duration = Duration(
            milliseconds: (call.arguments as num).toInt(),
          ),
        );
      case 'state':
        final state = switch (call.arguments as String?) {
          'playing' => PlayerState.playing,
          'paused' => PlayerState.paused,
          'completed' => PlayerState.completed,
          _ => PlayerState.stopped,
        };
        setState(() => _state = state);
        if (state == PlayerState.paused || state == PlayerState.completed) {
          unawaited(_saveProgress(force: true));
        }
      case 'error':
        setState(() {
          _state = PlayerState.stopped;
          _error = context.l10n.audioBookFailed(
            details: call.arguments?.toString() ?? 'Unknown player error',
          );
        });
    }
  }

  Future<Source> _sourceForBook() async {
    final saf = SafBookReference.decode(widget.book.filePath);
    if (saf != null) {
      final uri = await AndroidSafService.getDocumentUriInTree(
        saf.treeUri,
        saf.relativePath,
      );
      if (uri == null) {
        throw StateError('The linked audio file is unavailable.');
      }
      return UrlSource(uri);
    }
    if (AndroidSafService.isContentUri(widget.book.filePath)) {
      return UrlSource(widget.book.filePath);
    }
    final external = ExternalBookReference.decode(widget.book.filePath);
    return DeviceFileSource(external?.path ?? widget.book.filePath);
  }

  Future<String> _androidSourcePath() async {
    final saf = SafBookReference.decode(widget.book.filePath);
    if (saf != null) {
      final uri = await AndroidSafService.getDocumentUriInTree(
        saf.treeUri,
        saf.relativePath,
      );
      if (uri == null) {
        throw StateError('The linked audio file is unavailable.');
      }
      return uri;
    }
    if (AndroidSafService.isContentUri(widget.book.filePath)) {
      return widget.book.filePath;
    }
    final external = ExternalBookReference.decode(widget.book.filePath);
    return external?.path ?? widget.book.filePath;
  }

  Future<void> _openBook() async {
    try {
      final savedPosition = _savedPositionMs();
      if (_useNativePlayer) {
        await _nativePlayer.invokeMethod<void>('play', {
          'source': await _androidSourcePath(),
          'positionMs': savedPosition,
          'rate': _speed,
        });
      } else {
        await _player.setAudioContext(
          AudioContextConfig(focus: AudioContextConfigFocus.duckOthers).build(),
        );
        await _player.setReleaseMode(ReleaseMode.stop);
        await _player.setSource(await _sourceForBook());
        final duration = await _player.getDuration();
        if (duration != null && duration > Duration.zero) {
          _duration = duration;
          final clamped = Duration(
            milliseconds: savedPosition.clamp(0, duration.inMilliseconds),
          );
          if (clamped > Duration.zero) await _player.seek(clamped);
          _position = clamped;
        } else if (savedPosition > 0) {
          await _player.seek(Duration(milliseconds: savedPosition));
          _position = Duration(milliseconds: savedPosition);
        }
        _positionKnown = true;
        await _player.resume();
      }
      if (!mounted) return;
      setState(() => _error = null);
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = context.l10n.audioBookFailed(details: '$error'),
        );
      }
    }
  }

  int _savedPositionMs() {
    final locator = widget.book.lastReadCfi;
    if (locator != null && locator.startsWith('audio:')) {
      return int.tryParse(locator.substring('audio:'.length)) ?? 0;
    }
    if (_duration > Duration.zero) {
      return (widget.book.readProgress * _duration.inMilliseconds).round();
    }
    return 0;
  }

  void _onPosition(Duration position) {
    if (!mounted) return;
    setState(() {
      _position = position;
      _positionKnown = true;
    });
    if (DateTime.now().difference(_lastProgressSave) >=
        const Duration(seconds: 4)) {
      unawaited(_saveProgress());
    }
  }

  Future<void> _saveProgress({bool force = false}) async {
    if (_saveInFlight) return;
    if (!_positionKnown) return;
    if (!force && _position <= Duration.zero) return;
    _saveInFlight = true;
    try {
      await ref
          .read(bookRepositoryProvider)
          .updateAudioProgress(
            widget.book.id,
            positionMs: _position.inMilliseconds,
            durationMs: _duration.inMilliseconds,
          );
      _lastProgressSave = DateTime.now();
    } catch (_) {
      // A transient database error must not stop audio playback.
    } finally {
      _saveInFlight = false;
    }
  }

  Future<void> _seekBy(Duration offset) async {
    final end = _duration > Duration.zero ? _duration : _position + offset;
    final target = Duration(
      milliseconds: (_position + offset).inMilliseconds.clamp(
        0,
        end.inMilliseconds,
      ),
    );
    await _seekTo(target);
  }

  Future<void> _seekTo(Duration target) async {
    if (_useNativePlayer) {
      await _nativePlayer.invokeMethod<void>('seek', {
        'positionMs': target.inMilliseconds,
      });
    } else {
      await _player.seek(target);
    }
  }

  Future<void> _togglePlayback() async {
    if (_state == PlayerState.playing) {
      if (_useNativePlayer) {
        await _nativePlayer.invokeMethod<void>('pause');
      } else {
        await _player.pause();
      }
      await _saveProgress(force: true);
    } else {
      if (_state == PlayerState.completed) {
        await _seekTo(Duration.zero);
      }
      if (_useNativePlayer) {
        await _nativePlayer.invokeMethod<void>('resume');
      } else {
        await _player.resume();
      }
    }
  }

  String _formatDuration(Duration value) {
    final hours = value.inHours;
    final minutes = value.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = value.inSeconds.remainder(60).toString().padLeft(2, '0');
    return hours > 0 ? '$hours:$minutes:$seconds' : '$minutes:$seconds';
  }

  @override
  void dispose() {
    unawaited(_saveProgress(force: true));
    unawaited(_positionSubscription?.cancel());
    unawaited(_durationSubscription?.cancel());
    unawaited(_stateSubscription?.cancel());
    if (_useNativePlayer) {
      _nativePlayer.setMethodCallHandler(null);
      unawaited(_nativePlayer.invokeMethod<void>('dispose'));
    } else {
      unawaited(_player.dispose());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final maximum = _duration.inMilliseconds
        .toDouble()
        .clamp(1, double.maxFinite)
        .toDouble();
    final value = _position.inMilliseconds
        .toDouble()
        .clamp(0, maximum)
        .toDouble();
    return Scaffold(
      appBar: AppBar(title: Text(widget.book.title)),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 20, 24, 28),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    width: 220,
                    height: 220,
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(24),
                    ),
                    child: Icon(
                      Icons.headphones_outlined,
                      size: 104,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                  const SizedBox(height: 28),
                  Text(
                    widget.book.title,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleLarge,
                  ),
                  if (_error case final error?) ...[
                    const SizedBox(height: 12),
                    Text(
                      error,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ],
                  const SizedBox(height: 28),
                  Slider(
                    value: value,
                    max: maximum,
                    onChanged: _duration > Duration.zero
                        ? (value) => setState(
                            () => _position = Duration(
                              milliseconds: value.round(),
                            ),
                          )
                        : null,
                    onChangeEnd: _duration > Duration.zero
                        ? (value) =>
                              _seekTo(Duration(milliseconds: value.round()))
                        : null,
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(_formatDuration(_position)),
                      Text(_formatDuration(_duration)),
                    ],
                  ),
                  const SizedBox(height: 20),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      IconButton.filledTonal(
                        tooltip: '-10 seconds',
                        onPressed: () => _seekBy(const Duration(seconds: -10)),
                        icon: const Icon(Icons.replay_10),
                      ),
                      const SizedBox(width: 20),
                      SizedBox(
                        width: 72,
                        height: 72,
                        child: IconButton.filled(
                          tooltip: _state == PlayerState.playing
                              ? context.l10n.audioBookPause
                              : context.l10n.audioBookPlay,
                          onPressed: _error == null
                              ? _togglePlayback
                              : _openBook,
                          icon: Icon(
                            _state == PlayerState.playing
                                ? Icons.pause
                                : Icons.play_arrow,
                            size: 38,
                          ),
                        ),
                      ),
                      const SizedBox(width: 20),
                      IconButton.filledTonal(
                        tooltip: '+30 seconds',
                        onPressed: () => _seekBy(const Duration(seconds: 30)),
                        icon: const Icon(Icons.forward_30),
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  PopupMenuButton<double>(
                    initialValue: _speed,
                    onSelected: (speed) async {
                      setState(() => _speed = speed);
                      if (_useNativePlayer) {
                        await _nativePlayer.invokeMethod<void>('setRate', {
                          'rate': speed,
                        });
                      } else {
                        await _player.setPlaybackRate(speed);
                      }
                    },
                    itemBuilder: (_) => [
                      for (final speed in [0.75, 1.0, 1.25, 1.5, 2.0])
                        PopupMenuItem(value: speed, child: Text('$speed×')),
                    ],
                    child: TextButton.icon(
                      onPressed: null,
                      icon: const Icon(Icons.speed),
                      label: Text(context.l10n.audioBookSpeed(rate: _speed)),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
