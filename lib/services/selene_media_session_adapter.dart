import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_media_session/flutter_media_session.dart';
import 'package:flutter_media_session/flutter_media_session_platform_interface.dart';
import 'package:media_kit/media_kit.dart';

/// Bridges Selene playback to OS media controls (including Android PiP).
class SeleneMediaSessionAdapter implements MediaSessionAdapter {
  SeleneMediaSessionAdapter({
    required this.player,
    required this.title,
    this.onNext,
    this.onPrevious,
  });

  final Player player;
  final String title;
  final VoidCallback? onNext;
  final VoidCallback? onPrevious;
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  FlutterMediaSession? _session;

  @override
  void bind(FlutterMediaSession session) {
    unbind();
    _session = session;
    _subscriptions
      ..add(player.stream.playing.listen((_) => _syncPlaybackState()))
      ..add(player.stream.position.listen((_) => _syncPlaybackState()))
      ..add(player.stream.duration.listen((_) {
        _syncMetadata();
        _syncPlaybackState();
      }))
      ..add(player.stream.rate.listen((_) => _syncPlaybackState()))
      ..add(player.stream.buffer.listen((_) => _syncPlaybackState()))
      ..add(FlutterMediaSessionPlatform.instance.onMediaAction.listen(_handleAction));
    _syncMetadata();
    _syncPlaybackState();
  }

  @override
  void unbind() {
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }
    _subscriptions.clear();
    _session = null;
  }

  void _syncMetadata() {
    if (_session == null) return;
    FlutterMediaSessionPlatform.instance.updateMetadata(MediaMetadata(
      title: title.isEmpty ? 'Selene' : title,
      artist: 'Selene',
      duration: player.state.duration,
    )).catchError((error) {
      debugPrint('Selene PiP metadata update failed: $error');
    });
  }

  void _syncPlaybackState() {
    if (_session == null) return;
    final state = player.state;
    final status = state.buffering
        ? PlaybackStatus.buffering
        : state.completed
            ? PlaybackStatus.ended
            : state.playing
                ? PlaybackStatus.playing
                : PlaybackStatus.paused;
    FlutterMediaSessionPlatform.instance.updatePlaybackState(PlaybackState(
      status: status,
      position: state.position,
      speed: state.rate,
      bufferedPosition: state.buffer,
    )).catchError((error) {
      debugPrint('Selene PiP playback state update failed: $error');
    });
    FlutterMediaSessionPlatform.instance.updateAvailableActions({
      MediaAction.play,
      MediaAction.pause,
      MediaAction.seekTo,
      MediaAction.stop,
      if (onNext != null) MediaAction.skipToNext,
      if (onPrevious != null) MediaAction.skipToPrevious,
    }).catchError((error) {
      debugPrint('Selene PiP action update failed: $error');
    });
  }

  void _handleAction(MediaAction action) async {
    try {
      switch (action.name) {
        case 'play':
          await player.play();
          break;
        case 'pause':
          await player.pause();
          break;
        case 'stop':
          await player.pause();
          break;
        case 'seekTo':
          if (action.seekPosition != null) {
            await player.seek(action.seekPosition!);
          }
          break;
        case 'skipToNext':
          onNext?.call();
          break;
        case 'skipToPrevious':
          onPrevious?.call();
          break;
      }
    } catch (error) {
      debugPrint('Selene PiP action failed (${action.name}): $error');
    }
  }
}
