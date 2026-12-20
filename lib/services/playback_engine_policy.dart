enum PlaybackEngine { mediaKit, newTv }

enum PlaybackEngineMode { automatic, mediaKit, newTv }

/// One recovery session per video source. The caller must retain the
/// resume position until the replacement engine confirms its seek.
class PlaybackEnginePolicy {
  PlaybackEnginePolicy({required this.mode, required this.webSupported});
  final PlaybackEngineMode mode;
  final bool webSupported;
  final Set<PlaybackEngine> _attempted = {};
  Duration resumePosition = Duration.zero;

  PlaybackEngine initial({PlaybackEngine? preferred}) {
    _attempted.clear();
    resumePosition = Duration.zero;
    final engine = !webSupported || mode == PlaybackEngineMode.mediaKit
        ? PlaybackEngine.mediaKit
        : mode == PlaybackEngineMode.newTv
            ? PlaybackEngine.newTv
            : preferred ?? PlaybackEngine.mediaKit;
    _attempted.add(engine);
    return engine;
  }

  PlaybackEngine? alternate(PlaybackEngine current, Duration position) {
    if (position > resumePosition) resumePosition = position;
    _attempted.add(current);
    if (!webSupported || mode != PlaybackEngineMode.automatic) return null;
    final next = current == PlaybackEngine.mediaKit
        ? PlaybackEngine.newTv
        : PlaybackEngine.mediaKit;
    return _attempted.add(next) ? next : null;
  }
}
