import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:pip/pip.dart';
import 'package:gal/gal.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_media_session/flutter_media_session.dart';
import '../services/selene_media_session_adapter.dart';
import '../services/user_data_service.dart';
import 'newtv_player_view.dart';
import '../services/video_download_service.dart';
import 'mobile_player_controls.dart';
import 'pc_player_controls.dart';
import 'video_player_surface.dart';

class VideoPlayerWidget extends StatefulWidget {
  final VideoPlayerSurface surface;
  final String? url;
  final Map<String, String>? headers;
  final VoidCallback? onBackPressed;
  final Function(VideoPlayerWidgetController)? onControllerCreated;
  final VoidCallback? onReady;
  final VoidCallback? onPlaybackError;
  /// 播放打开失败或首帧/播放进度迟迟未启动时通知页面层自动换源。
  final ValueChanged<Object>? onPlaybackFailure;
  final VoidCallback? onNextEpisode;
  final VoidCallback? onPreviousEpisode;
  final VoidCallback? onVideoCompleted;
  final VoidCallback? onPause;
  final bool isLastEpisode;
  final Function(dynamic)? onCastStarted;
  final String? videoTitle;
  final int? currentEpisodeIndex;
  final int? totalEpisodes;
  final String? sourceName;
  final Function(bool isWebFullscreen)? onWebFullscreenChanged;
  final VoidCallback? onExitFullScreen;
  final bool live;
  final Function(bool isPipMode)? onPipModeChanged;

  const VideoPlayerWidget({
    super.key,
    this.surface = VideoPlayerSurface.mobile,
    this.url,
    this.headers,
    this.onBackPressed,
    this.onControllerCreated,
    this.onReady,
    this.onPlaybackError,
    this.onPlaybackFailure,
    this.onNextEpisode,
    this.onPreviousEpisode,
    this.onVideoCompleted,
    this.onPause,
    this.isLastEpisode = false,
    this.onCastStarted,
    this.videoTitle,
    this.currentEpisodeIndex,
    this.totalEpisodes,
    this.sourceName,
    this.onWebFullscreenChanged,
    this.onExitFullScreen,
    this.live = false,
    this.onPipModeChanged,
  });

  @override
  State<VideoPlayerWidget> createState() => _VideoPlayerWidgetState();
}

class VideoPlayerWidgetController {
  VideoPlayerWidgetController._(this._state);
  final _VideoPlayerWidgetState _state;

  Future<void> updateDataSource(
    String url, {
    Duration? startAt,
    Map<String, String>? headers,
  }) async {
    await _state._updateDataSource(
      url,
      startAt: startAt,
      headers: headers,
    );
  }

  Future<void> seekTo(Duration position) async {
    if (_state._newTvController != null) {
      await _state._newTvController!.seek(position);
      return;
    }
    await _state._player?.seek(position);
  }

  Duration? get currentPosition => _state._newTvController?.position ?? _state._player?.state.position;

  Duration? get duration => _state._newTvController?.duration ?? _state._player?.state.duration;

  bool get isPlaying => _state._newTvController?.isPlaying ?? _state._player?.state.playing ?? false;

  Future<void> pause() async {
    if (_state._newTvController != null) {
      await _state._newTvController!.pause();
      return;
    }
    await _state._player?.pause();
  }

  Future<void> play() async {
    if (_state._newTvController != null) {
      await _state._newTvController!.play();
      return;
    }
    await _state._player?.play();
  }

  void addProgressListener(VoidCallback listener) {
    _state._addProgressListener(listener);
  }

  void removeProgressListener(VoidCallback listener) {
    _state._removeProgressListener(listener);
  }

  Future<void> setSpeed(double speed) async {
    await _state._setPlaybackSpeed(speed);
  }

  double get playbackSpeed => _state._playbackSpeed.value;

  Future<void> setVolume(double volume) async {
    if (_state._newTvController != null) {
      await _state._newTvController!.setVolume(volume);
      return;
    }
    await _state._player?.setVolume(volume);
  }

  double? get volume => _state._player?.state.volume;

  void exitWebFullscreen() {
    _state._exitWebFullscreen();
  }

  Future<void> dispose() async {
    await _state._externalDispose();
  }

  bool get isPipMode => _state._isPipMode;
}

class _VideoPlayerWidgetState extends State<VideoPlayerWidget>
    with WidgetsBindingObserver {
  Player? _player;
  VideoController? _videoController;
  NewTvPlayerController? _newTvController;
  String _activeEngine = 'MediaKit';
  String _engineMode = 'automatic';
  bool _didEngineFallback = false;
  String? _artPlayerFailureReason;
  Timer? _artPlayerStartupTimer;
  Timer? _artPlayerErrorTimer;
  Duration _newTvStartAt = Duration.zero;
  bool _isInitialized = false;
  BoxFit _videoFit = BoxFit.contain;
  static const String _videoFitPreferenceKey = 'selene_video_fit';
  bool _hasCompleted = false;
  bool _isLoadingVideo = false;
  String? _currentUrl;
  Map<String, String>? _currentHeaders;
  final List<VoidCallback> _progressListeners = [];
  DateTime _lastProgressListenerUpdate =
      DateTime.fromMillisecondsSinceEpoch(0);
  StreamSubscription<Duration>? _positionSubscription;
  StreamSubscription<bool>? _playingSubscription;
  StreamSubscription<bool>? _completedSubscription;
  StreamSubscription<Duration>? _durationSubscription;
  StreamSubscription<String>? _errorSubscription;
  final ValueNotifier<double> _playbackSpeed = ValueNotifier<double>(1.0);
  bool _playerDisposed = false;
  VoidCallback? _exitWebFullscreenCallback;
  final Pip _pip = Pip();
  FlutterMediaSession? _mediaSession;
  SeleneMediaSessionAdapter? _mediaSessionAdapter;
  bool _isPipMode = false;
  static const MethodChannel _pipControlsChannel =
      MethodChannel('org.moontechlab.selene/pip_controls');
  Future<void> _dataSourceChangeQueue = Future<void>.value();
  int _dataSourceGeneration = 0;
  Timer? _autoPlayRecoveryTimer;
  Timer? _startupWatchdogTimer;
  Timer? _stallWatchdogTimer;
  Duration _startupPositionBaseline = Duration.zero;
  Duration _lastObservedPosition = Duration.zero;
  Timer? _progressWatchdogTimer;
  int _failureNotifiedGeneration = -1;
  bool _userPausedPlayback = false;
  // 首播必须等时间轴真正前进后，才启用播放中断流检测。
  bool _hasPlaybackStarted = false;
  DateTime? _startupWatchdogStartedAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _currentUrl = widget.url;
    _currentHeaders = widget.headers;
    if (Platform.isAndroid) {
      _pipControlsChannel.setMethodCallHandler(_handleNativePipMethod);
    }
    _initializePlayer();
    _setupPip();
    _registerPipObserver();
    widget.onControllerCreated?.call(VideoPlayerWidgetController._(this));
  }

  @override
  void didUpdateWidget(covariant VideoPlayerWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.headers != oldWidget.headers && widget.headers != null) {
      _currentHeaders = widget.headers;
    }
    if (widget.url != oldWidget.url && widget.url != null) {
      unawaited(_updateDataSource(widget.url!));
    }
    // 当前集数变化时同步更新 PiP 上一集/下一集按钮的可用状态。
    if (Platform.isAndroid && _isPipMode) {
      unawaited(_updateNativePipActions());
    }
  }

  bool _isHlsStream(String? url) {
    if (url == null || url.isEmpty) return false;
    final uri = Uri.tryParse(url);
    if (uri == null) return false;
    final path = uri.path.toLowerCase();
    final format = uri.queryParameters['format']?.toLowerCase();
    final type = uri.queryParameters['type']?.toLowerCase();
    return path.endsWith('.m3u8') || format == 'm3u8' || type == 'm3u8';
  }

  bool _shouldUseArtPlayer(String? url) {
    if (_engineMode == 'newTv') return true;
    if (_engineMode == 'mediaKit') return false;
    return _isHlsStream(url);
  }

  Future<void> _initializePlayer() async {
    if (_playerDisposed) return;
    _loadVideoFitPreference();
    _engineMode = 'mediaKit'; // ArtPlayer 已从正式版移除，统一使用 MediaKit。
    if (!mounted || _playerDisposed) return;
    if (_shouldUseArtPlayer(_currentUrl)) {
      _activateNewTvPlayer();
      if (!mounted || _playerDisposed) return;
      setState(() {
        _isInitialized = true;
        _isLoadingVideo = _currentUrl != null;
      });
      return;
    }
    _activeEngine = 'MediaKit';
    _player = Player();
    _videoController = VideoController(_player!);
    _setupPlayerListeners();
    if (_currentUrl != null) await _openCurrentMedia();
    if (!mounted || _playerDisposed) return;
    setState(() => _isInitialized = true);
  }

  void _activateNewTvPlayer() {
    _activeEngine = 'ArtPlayer（HLS.js）';
    _userPausedPlayback = false;
    final controller = NewTvPlayerController();
    controller.addListener(_handleNewTvStateChanged);
    _newTvController = controller;
    _artPlayerStartupTimer?.cancel();

    // 手动选择 ArtPlayer 时不因“等待时间过长”擅自切换内核。
    // 只有 WebView/ArtPlayer 明确报告初始化或媒体致命错误时才进入回退判断。
    // 智能自动模式仍保留启动超时保护。
    if (_engineMode != 'newTv' && _currentUrl != null) {
      _artPlayerStartupTimer = Timer(const Duration(seconds: 25), () {
        if (mounted &&
            !_playerDisposed &&
            _newTvController == controller &&
            !controller.isPlaying &&
            !controller.isReady &&
            !_userPausedPlayback &&
            controller.error == null) {
          unawaited(_fallbackToMediaKit(
            TimeoutException('ArtPlayer 在 25 秒内未能开始播放'),
          ));
        }
      });
    }
  }

  void _handleNewTvStateChanged() {
    if (!mounted || _playerDisposed) return;
    final controller = _newTvController;
    if (controller?.error != null) {
      // 已经进入播放状态时，单次媒体/网络错误不应切换内核。
      if (controller!.isPlaying) {
        controller.error = null;
        _artPlayerErrorTimer?.cancel();
      } else if (!_userPausedPlayback) {
        // 手动选择 ArtPlayer 时更宽容：等待 HLS.js 自行恢复；只有错误持续存在、
        // 且仍未开始播放，才认为该源确实无法由 ArtPlayer 播放。
        final errorGrace = _engineMode == 'newTv'
            ? const Duration(seconds: 30)
            : const Duration(seconds: 6);
        _artPlayerErrorTimer ??= Timer(errorGrace, () {
          _artPlayerErrorTimer = null;
          if (mounted &&
              !_playerDisposed &&
              identical(_newTvController, controller) &&
              !controller.isPlaying &&
              !_userPausedPlayback &&
              controller.error != null) {
            unawaited(_fallbackToMediaKit(StateError(controller.error!)));
          }
        });
      }
    } else {
      _artPlayerErrorTimer?.cancel();
    }
    if (_newTvController?.isPlaying == true ||
        _newTvController?.isReady == true) {
      _artPlayerStartupTimer?.cancel();
    }
    final now = DateTime.now();
    if (now.difference(_lastProgressListenerUpdate) >= const Duration(seconds: 2)) {
      _lastProgressListenerUpdate = now;
      for (final listener in List<VoidCallback>.from(_progressListeners)) {
        try { listener(); } catch (error) { debugPrint('播放进度监听回调失败：$error'); }
      }
    }
    if (_newTvController?.isReady == true && _isLoadingVideo) {
      setState(() => _isLoadingVideo = false);
    }
  }

  Future<void> _fallbackToMediaKit(Object error) async {
    if (_playerDisposed || _player != null || !mounted) return;
    _artPlayerStartupTimer?.cancel();
    _artPlayerErrorTimer?.cancel();
    debugPrint('ArtPlayer 确认无法播放，自动回退 MediaKit：$error');
    final oldController = _newTvController;
    _newTvController = null;
    oldController?.removeListener(_handleNewTvStateChanged);
    oldController?.dispose();
    _didEngineFallback = true;
    _artPlayerFailureReason = error.toString();
    _activeEngine = 'MediaKit（ArtPlayer 回退）';
    _player = Player();
    _videoController = VideoController(_player!);
    _setupPlayerListeners();
    if (mounted) setState(() { _isInitialized = true; _isLoadingVideo = true; });
    if (_currentUrl != null) await _openCurrentMedia();
  }

  Future<void> _openCurrentMedia({Duration? startAt}) async {
    if (_playerDisposed || _player == null || _currentUrl == null) {
      return;
    }
    final generation = _dataSourceGeneration;
    _userPausedPlayback = false;
    _hasPlaybackStarted = false;
    _startupWatchdogStartedAt = null;
    _startupPositionBaseline = startAt ?? Duration.zero;
    _lastObservedPosition = _startupPositionBaseline;
    _startupWatchdogTimer?.cancel();
    _stallWatchdogTimer?.cancel();
    _progressWatchdogTimer?.cancel();
    setState(() {
      _isLoadingVideo = true;
    });
    try {
      await _player!.open(
        Media(
          _currentUrl!,
          start: startAt,
          httpHeaders: _currentHeaders ?? const <String, String>{},
        ),
        play: true,
      ).timeout(const Duration(seconds: 45));
      if (!mounted || _playerDisposed || _player == null) return;
      await _player!.setRate(_playbackSpeed.value);
      if (!mounted || _playerDisposed) return;
      setState(() {
        _hasCompleted = false;
        _isLoadingVideo = false;
      });
      // 不只依赖 duration 流：部分视频源不返回总时长，duration 事件可能一直不来。
      widget.onReady?.call();
      _scheduleAutoPlayRecovery(generation);
      _scheduleStartupWatchdog(generation);
    } catch (error) {
      debugPrint('VideoPlayerWidget: failed to open media $error');
      if (error is TimeoutException) {
        await _replacePlayerAfterOpenTimeout();
      }
      if (mounted) {
        setState(() {
          _isLoadingVideo = false;
        });
        // 打开失败后交给页面层尝试下一条线路。
        _notifyPlaybackFailure(error, generation);
      }
    }
  }

  void _setupPlayerListeners() {
    if (_player == null) {
      return;
    }
    _positionSubscription?.cancel();
    _playingSubscription?.cancel();
    _completedSubscription?.cancel();
    _durationSubscription?.cancel();
    _errorSubscription?.cancel();

    _positionSubscription = _player!.stream.position.listen((position) {
      // 即使 UI 进度回调做节流，也要持续监测底层播放位置是否前进。
      if (position > _lastObservedPosition ||
          position + const Duration(seconds: 2) < _lastObservedPosition) {
        _lastObservedPosition = position;
        if (!_hasPlaybackStarted &&
            position > _startupPositionBaseline +
                const Duration(milliseconds: 700)) {
          _hasPlaybackStarted = true;
          _startupWatchdogTimer?.cancel();
          debugPrint('VideoPlayerWidget: 首次播放时间轴已推进，启动检测切换为播放中检测');
        }
        if (_hasPlaybackStarted) {
          _scheduleProgressStallWatchdog(_dataSourceGeneration);
        }
      }
      // media_kit 的 position 事件可能远高于 UI 和播放记录所需频率。
      // 播放记录每 10 秒才可能保存一次，因此每 2 秒通知一次即可，
      // 避免每帧遍历页面回调给主线程增加负担。
      final now = DateTime.now();
      if (now.difference(_lastProgressListenerUpdate) <
          const Duration(seconds: 2)) {
        return;
      }
      _lastProgressListenerUpdate = now;
      for (final listener in List<VoidCallback>.from(_progressListeners)) {
        try {
          listener();
        } catch (error) {
          debugPrint('VideoPlayerWidget: progress listener error $error');
        }
      }
    });

    _playingSubscription = _player!.stream.playing.listen((playing) {
      if (_isPipMode) unawaited(_updateNativePipActions());
      if (!mounted) return;
      if (!playing) {
        // 首播尚未真正推进时仍属于启动缓冲阶段，不得按播放中断流处理。
        if (_hasPlaybackStarted && !_userPausedPlayback && !_isLoadingVideo) {
          _schedulePlaybackStallWatchdog(_dataSourceGeneration);
        }
        setState(() {
          _hasCompleted = false;
        });
        _pip.setup(const PipOptions(
          autoEnterEnabled: false,
          aspectRatioX: 16,
          aspectRatioY: 9,
          preferredContentWidth: 480,
          preferredContentHeight: 270,
          controlStyle: 2,
        ));
      } else {
        // 用户恢复播放后重新允许错误恢复，并取消此前的停播检测。
        _userPausedPlayback = false;
        _stallWatchdogTimer?.cancel();
        _lastObservedPosition = _player?.state.position ?? _lastObservedPosition;
        if (_hasPlaybackStarted) {
          _scheduleProgressStallWatchdog(_dataSourceGeneration);
        } else {
          // 用户在首播缓冲期间手动暂停后又恢复，重新启动首播超时检测。
          _scheduleStartupWatchdog(_dataSourceGeneration);
        }
        _pip.setup(const PipOptions(
          autoEnterEnabled: true,
          aspectRatioX: 16,
          aspectRatioY: 9,
          preferredContentWidth: 480,
          preferredContentHeight: 270,
          controlStyle: 2,
        ));
      }
    });

    if (!widget.live) {
      _completedSubscription = _player!.stream.completed.listen((completed) {
        if (!mounted) return;
        if (completed && !_hasCompleted) {
          _hasCompleted = true;
          widget.onVideoCompleted?.call();
        }
      });
    }

    _durationSubscription = _player!.stream.duration.listen((duration) {
      if (!mounted) return;
      if (duration != Duration.zero) {
        if (_isLoadingVideo) {
          setState(() {
            _isLoadingVideo = false;
          });
        }
        widget.onReady?.call();
      }
    });

    _errorSubscription = _player!.stream.error.listen((message) {
      if (!mounted) return;
      // Native errors may be recoverable; let the progress watchdog confirm a stall.
      debugPrint('VideoPlayerWidget: media error: $message');
      if (_hasCompleted || _userPausedPlayback) return;
      if (!_hasPlaybackStarted) {
        if (_startupWatchdogTimer?.isActive != true) {
          _scheduleStartupWatchdog(_dataSourceGeneration);
        }
      } else if (_player?.state.playing == true) {
        if (_progressWatchdogTimer?.isActive != true) {
          _scheduleProgressStallWatchdog(_dataSourceGeneration);
        }
      } else if (_stallWatchdogTimer?.isActive != true) {
        _scheduleAutoPlayRecovery(_dataSourceGeneration);
        _schedulePlaybackStallWatchdog(_dataSourceGeneration);
      }
    });
  }

  Future<void> _updateDataSource(
    String url, {
    Duration? startAt,
    Map<String, String>? headers,
  }) async {
    if (_playerDisposed) return;

    final generation = ++_dataSourceGeneration;
    final wantsArtPlayer = _shouldUseArtPlayer(url);
    final isArtPlayerActive = _newTvController != null;
    if (wantsArtPlayer != isArtPlayerActive) {
      _autoPlayRecoveryTimer?.cancel();
      _startupWatchdogTimer?.cancel();
      _stallWatchdogTimer?.cancel();
      _progressWatchdogTimer?.cancel();
      _userPausedPlayback = false;
      _currentUrl = url;
      if (headers != null) _currentHeaders = headers;
      _newTvStartAt = startAt ?? Duration.zero;
      _artPlayerStartupTimer?.cancel();

      if (wantsArtPlayer) {
        await _positionSubscription?.cancel();
        await _playingSubscription?.cancel();
        await _completedSubscription?.cancel();
        await _durationSubscription?.cancel();
        await _errorSubscription?.cancel();
        await _player?.dispose();
        _player = null;
        _videoController = null;
        _activateNewTvPlayer();
        if (mounted) {
          setState(() {
            _isInitialized = true;
            _isLoadingVideo = true;
            _didEngineFallback = false;
          });
        }
      } else {
        final oldController = _newTvController;
        _newTvController = null;
        oldController?.removeListener(_handleNewTvStateChanged);
        oldController?.dispose();
        _player = Player();
        _videoController = VideoController(_player!);
        _setupPlayerListeners();
        if (mounted) {
          setState(() {
            _isInitialized = true;
            _isLoadingVideo = true;
            _didEngineFallback = false;
            _activeEngine = 'MediaKit';
          });
        }
        await _openCurrentMedia(startAt: startAt);
      }
      return;
    }
    if (_newTvController != null) {
      _currentUrl = url;
      if (headers != null) _currentHeaders = headers;
      _newTvStartAt = startAt ?? Duration.zero;
      _userPausedPlayback = false;
      if (mounted) setState(() => _isLoadingVideo = true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _newTvController != null) {
          unawaited(_newTvController!.seek(_newTvStartAt));
        }
      });
      return;
    }
    _autoPlayRecoveryTimer?.cancel();
    _startupWatchdogTimer?.cancel();
    _stallWatchdogTimer?.cancel();
    _userPausedPlayback = false;
    _hasPlaybackStarted = false;
    _startupWatchdogStartedAt = null;
    _startupPositionBaseline = startAt ?? Duration.zero;
    _lastObservedPosition = _startupPositionBaseline;
    _progressWatchdogTimer?.cancel();
    _currentUrl = url;
    if (headers != null) _currentHeaders = headers;

    final previousChange = _dataSourceChangeQueue;
    final completion = Completer<void>();
    _dataSourceChangeQueue = completion.future;
    var keepQueueUntilRecoveryCompletes = false;
    try {
      await previousChange;
      if (_playerDisposed || generation != _dataSourceGeneration) return;

      if (_player == null) {
        // 上一次 open 超时后若实例重建失败，在这里补建并继续打开当前备用源。
        _player = Player();
        _videoController = VideoController(_player!);
        _setupPlayerListeners();
        if (mounted) {
          setState(() => _isInitialized = true);
        }
      }

      if (mounted) {
        setState(() => _isLoadingVideo = true);
      }

      final currentSpeed = _player!.state.rate;
      final openOperation = _player!.open(
        Media(
          url,
          start: startAt,
          httpHeaders: _currentHeaders ?? const <String, String>{},
        ),
        play: true,
      );
      try {
        await openOperation.timeout(const Duration(seconds: 45));
      } on TimeoutException {
        // Future.timeout 不会取消 media_kit 的原生 open。先释放旧 Player 实例，
        // 再释放队列并创建新实例，避免备用源永远排在一个卡死的 open 后面。
        keepQueueUntilRecoveryCompletes = true;
        await _replacePlayerAfterOpenTimeout();
        if (!completion.isCompleted) completion.complete();
        keepQueueUntilRecoveryCompletes = false;
        rethrow;
      }

      if (_playerDisposed || generation != _dataSourceGeneration) return;
      _playbackSpeed.value = currentSpeed;
      await _player!.setRate(currentSpeed);
      if (mounted && generation == _dataSourceGeneration) {
        setState(() {
          _hasCompleted = false;
          _isLoadingVideo = false;
        });
        // 成功打开新媒体后主动通知页面层，避免仅依赖 duration 流变化
        // 来关闭切换蒙版（连续切换到相同时长的视频时可能没有预期的变化事件）。
        widget.onReady?.call();
        _scheduleAutoPlayRecovery(generation);
        _scheduleStartupWatchdog(generation);
      }
    } catch (error, stackTrace) {
      debugPrint('VideoPlayerWidget: source switch failed: $error\\n$stackTrace');
      if (mounted && generation == _dataSourceGeneration) {
        setState(() => _isLoadingVideo = false);
        // 失败只关闭切换蒙版并通知页面层尝试备用线路。
        _notifyPlaybackFailure(error, generation);
      }
    } finally {
      // 普通成功/失败路径在此释放；超时路径在旧 Player 替换后主动释放队列。
      if (!keepQueueUntilRecoveryCompletes && !completion.isCompleted) {
        completion.complete();
      }
    }
  }

  /// media_kit 的 open 超时后，旧原生 Player 可能仍卡在加载操作中。
  /// 将旧实例隔离并重建播放器，再允许队列中的备用源继续打开。
  Future<void> _replacePlayerAfterOpenTimeout() async {
    final timedOutPlayer = _player;

    _autoPlayRecoveryTimer?.cancel();
    _startupWatchdogTimer?.cancel();
    _stallWatchdogTimer?.cancel();
    _progressWatchdogTimer?.cancel();
    _positionSubscription?.cancel();
    _playingSubscription?.cancel();
    _completedSubscription?.cancel();
    _durationSubscription?.cancel();
    _errorSubscription?.cancel();

    _positionSubscription = null;
    _playingSubscription = null;
    _completedSubscription = null;
    _durationSubscription = null;
    _errorSubscription = null;
    _player = null;
    _videoController = null;

    try {
      await timedOutPlayer?.dispose().timeout(const Duration(seconds: 5));
    } catch (error) {
      debugPrint('释放超时播放器实例时出现异常，继续重建: $error');
    }

    if (!mounted || _playerDisposed) return;

    try {
      _player = Player();
      _videoController = VideoController(_player!);
      _setupPlayerListeners();
      setState(() {
        _isInitialized = true;
        _isLoadingVideo = false;
      });
    } catch (error) {
      debugPrint('重建播放器实例失败: $error');
      _player = null;
      _videoController = null;
    }
  }

  void _scheduleAutoPlayRecovery(int generation) {
    _autoPlayRecoveryTimer?.cancel();
    _autoPlayRecoveryTimer = Timer(const Duration(seconds: 2), () async {
      if (!mounted ||
          _playerDisposed ||
          generation != _dataSourceGeneration ||
          _userPausedPlayback ||
          _player == null ||
          _player!.state.playing) {
        return;
      }

      // open(play: true) 偶尔未能启动底层播放时，仅补发一次 play。
      // 用户主动暂停、已切换到新集或播放器已释放时绝不自动恢复。
      try {
        debugPrint('VideoPlayerWidget: auto-play did not start; retrying once');
        await _player!.play();
      } catch (error) {
        debugPrint('VideoPlayerWidget: auto-play recovery failed: $error');
      }
    });
  }

  /// 首播阶段给予慢速线路更长的连接/缓冲时间。
  /// 先等待 45 秒；若底层仍明确处于 buffering，最多宽限到 60 秒。
  /// 只有超时且时间轴仍未推进才触发自动换源。
  void _scheduleStartupWatchdog(int generation) {
    _startupWatchdogTimer?.cancel();
    _startupWatchdogStartedAt ??= DateTime.now();
    _startupWatchdogTimer = Timer(const Duration(seconds: 45), () {
      _checkStartupWatchdog(generation);
    });
  }

  void _checkStartupWatchdog(int generation) {
    if (!mounted ||
        _playerDisposed ||
        generation != _dataSourceGeneration ||
        _userPausedPlayback ||
        _player == null ||
        _hasPlaybackStarted) {
      return;
    }

    final state = _player!.state;
    final requiredPosition =
        _startupPositionBaseline + const Duration(milliseconds: 700);
    if (state.position >= requiredPosition) {
      _hasPlaybackStarted = true;
      _startupWatchdogTimer?.cancel();
      return;
    }

    final startedAt = _startupWatchdogStartedAt ??= DateTime.now();
    final elapsed = DateTime.now().difference(startedAt);
    if (state.buffering && elapsed < const Duration(seconds: 60)) {
      debugPrint('VideoPlayerWidget: 首源仍在缓冲，延长等待后再判断是否切源');
      _startupWatchdogTimer = Timer(const Duration(seconds: 8), () {
        _checkStartupWatchdog(generation);
      });
      return;
    }

    _notifyPlaybackFailure(
      StateError('视频首播等待超时（已等待 ${elapsed.inSeconds} 秒，播放进度仍未推进）'),
      generation,
    );
  }

  /// 播放状态仍显示 playing、但时间轴长时间不前进时，也要判定为卡流。
  /// 每次收到新的 position 都会刷新这个 watchdog；直播不使用该规则。
  void _scheduleProgressStallWatchdog(int generation) {
    if (widget.live || _userPausedPlayback || !_hasPlaybackStarted) return;
    _progressWatchdogTimer?.cancel();
    _progressWatchdogTimer = Timer(const Duration(seconds: 60), () {
      if (!mounted ||
          _playerDisposed ||
          generation != _dataSourceGeneration ||
          _userPausedPlayback ||
          _player == null ||
          !_player!.state.playing) {
        return;
      }

      final position = _player!.state.position;
      if (position > _lastObservedPosition) {
        _lastObservedPosition = position;
        _scheduleProgressStallWatchdog(generation);
        return;
      }

      _notifyPlaybackFailure(
        StateError('播放进度连续 60 秒没有推进'),
        generation,
      );
    });
  }

  /// 播放已经开始后若意外停播（不是用户主动暂停），等待一段缓冲时间后
  /// 再判定线路失效，覆盖播放中途断流的情况。
  void _schedulePlaybackStallWatchdog(int generation) {
    if (!_hasPlaybackStarted) return;
    _stallWatchdogTimer?.cancel();
    _stallWatchdogTimer = Timer(const Duration(seconds: 60), () {
      if (!mounted ||
          _playerDisposed ||
          generation != _dataSourceGeneration ||
          _userPausedPlayback ||
          _player == null ||
          _player!.state.playing) {
        return;
      }
      _notifyPlaybackFailure(
        StateError('播放过程中线路停止响应'),
        generation,
      );
    });
  }

  void _notifyPlaybackFailure(Object error, int generation) {
    if (!mounted ||
        _playerDisposed ||
        generation != _dataSourceGeneration ||
        _failureNotifiedGeneration == generation ||
        _userPausedPlayback) {
      return;
    }

    _failureNotifiedGeneration = generation;
    _startupWatchdogTimer?.cancel();
    _stallWatchdogTimer?.cancel();
    _progressWatchdogTimer?.cancel();
    _autoPlayRecoveryTimer?.cancel();
    if (widget.onPlaybackFailure != null) {
      widget.onPlaybackFailure!(error);
    } else {
      widget.onPlaybackError?.call();
    }
  }

  void _handleUserPause() {
    _userPausedPlayback = true;
    _startupWatchdogTimer?.cancel();
    _stallWatchdogTimer?.cancel();
    _progressWatchdogTimer?.cancel();
    _autoPlayRecoveryTimer?.cancel();
    widget.onPause?.call();
  }

  void _addProgressListener(VoidCallback listener) {
    if (!_progressListeners.contains(listener)) {
      _progressListeners.add(listener);
    }
  }

  void _removeProgressListener(VoidCallback listener) {
    _progressListeners.remove(listener);
  }

  Future<void> _setPlaybackSpeed(double speed) async {
    _playbackSpeed.value = speed;
    if (_newTvController != null) {
      await _newTvController!.setRate(speed);
      return;
    }
    await _player?.setRate(speed);
  }

  void _exitWebFullscreen() {
    _exitWebFullscreenCallback?.call();
  }

  void _setupPip() {
    if (!Platform.isAndroid && !Platform.isIOS) {
      return;
    }
    _pip.setup(const PipOptions(
      autoEnterEnabled: true,
      aspectRatioX: 16,
      aspectRatioY: 9,
      preferredContentWidth: 480,
      preferredContentHeight: 270,
      controlStyle: 2,
    ));
  }

  void _registerPipObserver() {
    if (!Platform.isAndroid && !Platform.isIOS) {
      return;
    }
    _pip.registerStateChangedObserver(PipStateChangedObserver(
      onPipStateChanged: (state, error) {
        if (!mounted) return;
        switch (state) {
          case PipState.pipStateStarted:
            debugPrint('PiP started successfully');
            if (mounted) {
              setState(() => _isPipMode = true);
              widget.onPipModeChanged?.call(true);
            }
            break;
          case PipState.pipStateStopped:
            debugPrint('PiP stopped');
            if (mounted) {
              setState(() {
                _isPipMode = false;
              });
              widget.onPipModeChanged?.call(false);
            }
            break;
          case PipState.pipStateFailed:
            debugPrint('PiP failed: $error');
            if (mounted) {
              setState(() => _isPipMode = false);
              widget.onPipModeChanged?.call(false);
            }
            break;
        }
      },
    ));
  }

  Future<void> _handleNativePipMethod(MethodCall call) async {
    if (call.method != 'action' || _playerDisposed) return;
    switch (call.arguments as String?) {
      case 'play':
        await _player?.play();
        break;
      case 'pause':
        await _player?.pause();
        break;
      case 'previous':
        widget.onPreviousEpisode?.call();
        break;
      case 'next':
        widget.onNextEpisode?.call();
        break;
    }
  }

  Future<void> _updateNativePipActions() async {
    if (!Platform.isAndroid || _player == null || _playerDisposed) return;
    try {
      await _pipControlsChannel.invokeMethod<void>('setActions', {
        'isPlaying': _player!.state.playing,
        'hasPrevious': (widget.currentEpisodeIndex ?? 0) > 0 &&
            widget.onPreviousEpisode != null,
        'hasNext': !widget.isLastEpisode && widget.onNextEpisode != null,
      });
    } catch (error) {
      debugPrint('更新 Android 画中画按钮失败: $error');
    }
  }

  Future<void> _enterPipMode() async {
    debugPrint('_enterPipMode');
    try {
      var support = await _pip.isSupported();
      if (!support) {
        debugPrint('Device does not support PiP!');
        return;
      }
      await _player?.play();
      // Android only exposes transport buttons in PiP when an active MediaSession
      // is registered. Bind it to the same player and route Next to the episode list.
      if (Platform.isAndroid && _player != null) {
        final session = _mediaSession ??= FlutterMediaSession();
        await session.activate();
        _mediaSessionAdapter?.unbind();
        final adapter = SeleneMediaSessionAdapter(
          player: _player!,
          title: widget.currentEpisodeIndex == null
              ? (widget.videoTitle ?? 'Selene')
              : '${widget.videoTitle ?? 'Selene'} - 第${widget.currentEpisodeIndex! + 1}集',
          onNext: widget.isLastEpisode ? null : widget.onNextEpisode,
          onPrevious: (widget.currentEpisodeIndex ?? 0) > 0
              ? widget.onPreviousEpisode
              : null,
        );
        _mediaSessionAdapter = adapter;
        session.bind(adapter);
      }
      if (Platform.isAndroid) {
        await _updateNativePipActions();
      }
      await _pip.start();
      if (Platform.isAndroid) {
        await _updateNativePipActions();
      }
    } catch (e) {
      debugPrint('Failed to enter PiP mode: $e');
      _setupPip();
    }
  }

  Future<void> _externalDispose() async {
    if (!mounted || _playerDisposed) {
      return;
    }
    await _disposePlayer();
  }

  Future<void> _disposePlayer() async {
    if (_playerDisposed) {
      return;
    }
    _playerDisposed = true;
    _artPlayerStartupTimer?.cancel();
    _artPlayerErrorTimer?.cancel();
    _autoPlayRecoveryTimer?.cancel();
    _startupWatchdogTimer?.cancel();
    _stallWatchdogTimer?.cancel();
    _progressWatchdogTimer?.cancel();
    _positionSubscription?.cancel();
    _playingSubscription?.cancel();
    _completedSubscription?.cancel();
    _durationSubscription?.cancel();
    _errorSubscription?.cancel();
    _progressListeners.clear();
    _mediaSessionAdapter?.unbind();
    _mediaSessionAdapter = null;
    try {
      await _mediaSession?.deactivate();
    } catch (error) {
      debugPrint('关闭系统媒体会话失败: $error');
    }
    _mediaSession = null;
    _newTvController?.removeListener(_handleNewTvStateChanged);
    _newTvController?.dispose();
    _newTvController = null;
    await _player?.dispose();
    _player = null;
    _videoController = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (_player == null) {
      return;
    }
    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.inactive:
      case AppLifecycleState.hidden:
        break;
      case AppLifecycleState.resumed:
        break;
      case AppLifecycleState.detached:
        break;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (Platform.isAndroid) {
      _pipControlsChannel.setMethodCallHandler(null);
    }
    if (Platform.isAndroid || Platform.isIOS) {
      _pip.unregisterStateChangedObserver();
      _pip.dispose();
    }
    _disposePlayer();
    _playbackSpeed.dispose();
    super.dispose();
  }

  Future<void> _loadVideoFitPreference() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final savedFit = preferences.getString(_videoFitPreferenceKey);
      final fit = switch (savedFit) {
        'cover' => BoxFit.cover,
        'fill' => BoxFit.fill,
        _ => BoxFit.contain,
      };
      if (mounted) setState(() => _videoFit = fit);
    } catch (error) {
      debugPrint('读取画面比例设置失败: $error');
    }
  }

  Future<void> _setVideoFit(BoxFit fit) async {
    if (!mounted) return;
    setState(() => _videoFit = fit);
    final value = switch (fit) {
      BoxFit.cover => 'cover',
      BoxFit.fill => 'fill',
      _ => 'contain',
    };
    try {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString(_videoFitPreferenceKey, value);
    } catch (error) {
      debugPrint('保存画面比例设置失败: $error');
    }
  }

  Future<void> _downloadCurrentVideo(Duration duration) async {
    final url = _currentUrl?.trim() ?? '';
    if (url.isEmpty || widget.live) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('当前视频暂不支持下载')),
      );
      return;
    }
    if (!Platform.isAndroid) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('视频下载目前仅支持 Android')),
      );
      return;
    }

    final downloadDuration = duration > Duration.zero
        ? duration
        : (_player?.state.duration ?? Duration.zero);
    final progress = ValueNotifier<double>(0);
    final status = ValueNotifier<String>('正在连接视频源...');
    String? downloadedFilePath;
    final dialogFuture = showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF202020),
        title: const Text('下载 MP4 视频', style: TextStyle(color: Colors.white)),
        content: SizedBox(
          width: 320,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ValueListenableBuilder<double>(
                valueListenable: progress,
                builder: (context, value, _) => LinearProgressIndicator(
                  value: value > 0 ? value : null,
                  minHeight: 6,
                  borderRadius: BorderRadius.circular(6),
                ),
              ),
              const SizedBox(height: 14),
              ValueListenableBuilder<String>(
                valueListenable: status,
                builder: (context, value, _) => Text(
                  value,
                  style: const TextStyle(color: Colors.white70, fontSize: 13),
                ),
              ),
              const SizedBox(height: 6),
              ValueListenableBuilder<double>(
                valueListenable: progress,
                builder: (context, value, _) => Text(
                  value > 0 ? '${(value * 100).round()}%' : '正在读取视频时长并下载...',
                  style: const TextStyle(color: Colors.white, fontSize: 12),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    var dialogClosed = false;
    void closeDialog() {
      if (!dialogClosed && mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        dialogClosed = true;
      }
    }

    try {
      final episode = widget.currentEpisodeIndex == null
          ? '视频'
          : '第${widget.currentEpisodeIndex! + 1}集';
      final outputPath = await VideoDownloadService.download(
        url: url,
        title: widget.videoTitle ?? 'Selene视频',
        episode: episode,
        headers: _currentHeaders,
        duration: downloadDuration,
        onStatus: (value) {
          status.value = value;
        },
        onProgress: (value) {
          progress.value = value;
          status.value = '正在下载并封装 MP4...';
        },
      );

      downloadedFilePath = outputPath;
      status.value = '下载完成，正在保存到相册...';
      if (!await Gal.hasAccess(toAlbum: true)) {
        await Gal.requestAccess(toAlbum: true);
      }
      await Gal.putVideo(outputPath, album: 'Selene');

      // Keep the app-private MP4 copy so it remains visible in Download Manager.
      closeDialog();
      await dialogFuture;
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text('$episode 已保存到相册「Selene」')),
        );
      }
    } catch (error) {
      closeDialog();
      await dialogFuture;
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text(downloadedFilePath == null
                ? '视频下载失败：$error'
                : '保存到相册失败：$error\nMP4 文件仍保存在：$downloadedFilePath'),
            duration: const Duration(seconds: 5),
          ),
        );
      }
    } finally {
      progress.dispose();
      status.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_newTvController != null) {
      return Container(
        color: Colors.black,
        child: _isInitialized
            ? Stack(
                fit: StackFit.expand,
                children: [
                  NewTvPlayerView(
                    url: _currentUrl ?? '',
                    headers: _currentHeaders ?? const <String, String>{},
                    startAt: _newTvStartAt,
                    live: widget.live,
                    controller: _newTvController!,
                    onReady: () {
                      if (!mounted) return;
                      setState(() => _isLoadingVideo = false);
                      widget.onReady?.call();
                    },
                    onError: (error) {
                      // WebView 资源加载错误不一定代表视频无法播放（例如可恢复的
                      // CDN/脚本请求错误）；由 25 秒启动检测或播放器致命错误决定回退。
                      debugPrint('ArtPlayer WebView 资源错误，继续尝试播放：$error');
                    },
                  ),
                  if (_isLoadingVideo)
                    const Center(child: CircularProgressIndicator(color: Colors.white)),
                  Positioned(
                    top: 8,
                    right: 8,
                    child: IconButton(
                      tooltip: '播放器信息',
                      icon: const Icon(Icons.info_outline, color: Colors.white),
                      onPressed: () => showDialog<void>(
                        context: context,
                        builder: (context) => AlertDialog(
                          title: const Text('播放器信息'),
                          content: Text('当前播放器：$_activeEngine\n回退状态：${_didEngineFallback ? '已从 ArtPlayer 回退到 MediaKit' : '未发生回退'}${_artPlayerFailureReason == null ? '' : '\n回退原因：$_artPlayerFailureReason'}\n画中画：ArtPlayer 模式暂不支持系统画中画'),
                          actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('关闭'))],
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    left: 12,
                    right: 12,
                    bottom: 12,
                    child: SafeArea(
                      top: false,
                      child: Row(
                        children: [
                          IconButton(
                            tooltip: _newTvController!.isPlaying ? '暂停' : '播放',
                            onPressed: () {
                              if (_newTvController!.isPlaying) {
                                _userPausedPlayback = true;
                                _artPlayerStartupTimer?.cancel();
                                _artPlayerErrorTimer?.cancel();
                                unawaited(_newTvController!.pause());
                              } else {
                                _userPausedPlayback = false;
                                unawaited(_newTvController!.play());
                              }
                            },
                            icon: Icon(_newTvController!.isPlaying ? Icons.pause : Icons.play_arrow, color: Colors.white),
                          ),
                          IconButton(
                            tooltip: '后退 10 秒',
                            onPressed: () => unawaited(_newTvController!.seek(
                              _newTvController!.position - const Duration(seconds: 10),
                            )),
                            icon: const Icon(Icons.replay_10, color: Colors.white),
                          ),
                          Expanded(
                            child: ListenableBuilder(
                              listenable: _newTvController!,
                              builder: (context, _) {
                                final duration = _newTvController!.duration;
                                final position = _newTvController!.position;
                                final max = duration.inMilliseconds > 0 ? duration.inMilliseconds.toDouble() : 1.0;
                                return Slider(
                                  value: position.inMilliseconds.clamp(0, max.toInt()).toDouble(),
                                  max: max,
                                  onChanged: duration > Duration.zero
                                      ? (value) => unawaited(_newTvController!.seek(Duration(milliseconds: value.round())))
                                      : null,
                                );
                              },
                            ),
                          ),
                          IconButton(
                            tooltip: '快进 10 秒',
                            onPressed: () => unawaited(_newTvController!.seek(
                              _newTvController!.position + const Duration(seconds: 10),
                            )),
                            icon: const Icon(Icons.forward_10, color: Colors.white),
                          ),
                          if (widget.onPreviousEpisode != null)
                            IconButton(onPressed: widget.onPreviousEpisode, icon: const Icon(Icons.skip_previous, color: Colors.white)),
                          if (widget.onNextEpisode != null)
                            IconButton(onPressed: widget.onNextEpisode, icon: const Icon(Icons.skip_next, color: Colors.white)),
                        ],
                      ),
                    ),
                  ),
                ],
              )
            : const Center(child: CircularProgressIndicator(color: Colors.white)),
      );
    }
    return Container(
      color: Colors.black,
      child: _isInitialized && _videoController != null
          ? Video(
              controller: _videoController!,
              fit: _videoFit,
              controls: (state) {
                return widget.surface == VideoPlayerSurface.desktop
                    ? PCPlayerControls(
                        state: state,
                        player: _player!,
                        onBackPressed: widget.onBackPressed,
                        onNextEpisode: widget.onNextEpisode,
                        onPause: _handleUserPause,
                        videoUrl: _currentUrl ?? '',
                        isLastEpisode: widget.isLastEpisode,
                        isLoadingVideo: _isLoadingVideo,
                        onCastStarted: widget.onCastStarted,
                        videoTitle: widget.videoTitle,
                        currentEpisodeIndex: widget.currentEpisodeIndex,
                        totalEpisodes: widget.totalEpisodes,
                        sourceName: widget.sourceName,
                        onWebFullscreenChanged: widget.onWebFullscreenChanged,
                        onExitWebFullscreenCallbackReady: (callback) {
                          _exitWebFullscreenCallback = callback;
                        },
                        onExitFullScreen: widget.onExitFullScreen,
                        live: widget.live,
                        playbackSpeedListenable: _playbackSpeed,
                        onSetSpeed: _setPlaybackSpeed,
                        videoFit: _videoFit,
                        onVideoFitChanged: _setVideoFit,
                        playerEngineLabel: _activeEngine,
                        playerFallbackStatus: _didEngineFallback ? '已从 ArtPlayer 自动回退到 MediaKit' : '未发生回退',
                        playerFailureReason: _artPlayerFailureReason,
                      )
                    : MobilePlayerControls(
                        player: _player!,
                        state: state,
                        onControlsVisibilityChanged: (_) {},
                        onBackPressed: widget.onBackPressed,
                        onFullscreenChange: (_) {},
                        onNextEpisode: widget.onNextEpisode,
                        onPause: _handleUserPause,
                        videoUrl: _currentUrl ?? '',
                        isLastEpisode: widget.isLastEpisode,
                        isLoadingVideo: _isLoadingVideo,
                        onCastStarted: widget.onCastStarted,
                        videoTitle: widget.videoTitle,
                        currentEpisodeIndex: widget.currentEpisodeIndex,
                        totalEpisodes: widget.totalEpisodes,
                        sourceName: widget.sourceName,
                        onExitFullScreen: widget.onExitFullScreen,
                        live: widget.live,
                        playbackSpeedListenable: _playbackSpeed,
                        onSetSpeed: _setPlaybackSpeed,
                        videoFit: _videoFit,
                        onVideoFitChanged: _setVideoFit,
                        onEnterPipMode: _enterPipMode,
                        isPipMode: _isPipMode,
                        playerEngineLabel: _activeEngine,
                        playerFallbackStatus: _didEngineFallback ? '已从 ArtPlayer 自动回退到 MediaKit' : '未发生回退',
                        playerFailureReason: _artPlayerFailureReason,
                        onDownload: () => _downloadCurrentVideo(
                          _player?.state.duration ?? Duration.zero,
                        ),
                      );
              },
            )
          : const Center(
              child: CircularProgressIndicator(
                color: Colors.white,
              ),
            ),
    );
  }
}
