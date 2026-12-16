import 'dart:io';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:pip/pip.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../widgets/mobile_player_controls.dart';
import '../widgets/pc_player_controls.dart';

/// 内置本地文件播放器。
class LocalDownloadPlayerScreen extends StatefulWidget {
  const LocalDownloadPlayerScreen({
    super.key,
    required this.path,
    required this.title,
  });

  final String path;
  final String title;

  @override
  State<LocalDownloadPlayerScreen> createState() => _LocalDownloadPlayerScreenState();
}

class _LocalDownloadPlayerScreenState extends State<LocalDownloadPlayerScreen> {
  late final Player _player;
  late final VideoController _controller;
  bool _loading = true;
  String? _error;
  BoxFit _videoFit = BoxFit.contain;
  static const String _videoFitPreferenceKey = 'selene_video_fit';
  final ValueNotifier<double> _playbackSpeed = ValueNotifier<double>(1.0);
  final Pip _pip = Pip();
  bool _isPipMode = false;

  bool get _isDesktop =>
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;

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
      debugPrint('读取本地播放器画面比例失败: $error');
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
      debugPrint('保存本地播放器画面比例失败: $error');
    }
  }

  Future<void> _setPlaybackSpeed(double speed) async {
    _playbackSpeed.value = speed;
    await _player.setRate(speed);
    if (mounted) setState(() {});
  }

  void _setupPip() {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    _pip.setup(const PipOptions(
      autoEnterEnabled: true,
      aspectRatioX: 16,
      aspectRatioY: 9,
      preferredContentWidth: 480,
      preferredContentHeight: 270,
      controlStyle: 2,
    ));
    _pip.registerStateChangedObserver(PipStateChangedObserver(
      onPipStateChanged: (state, error) {
        if (!mounted) return;
        if (state == PipState.pipStateStarted) {
          setState(() => _isPipMode = true);
        } else if (state == PipState.pipStateStopped ||
            state == PipState.pipStateFailed) {
          setState(() => _isPipMode = false);
        }
      },
    ));
  }

  Future<void> _enterPipMode() async {
    try {
      if (!await _pip.isSupported()) return;
      await _player.play();
      await _pip.start();
    } catch (error) {
      debugPrint('本地播放器进入画中画失败: $error');
    }
  }

  @override
  void initState() {
    super.initState();
    _player = Player();
    _controller = VideoController(_player);
    _loadVideoFitPreference();
    _setupPip();
    _player.stream.error.listen((message) {
      if (!mounted || message.isEmpty) return;
      setState(() {
        _loading = false;
        _error = message;
      });
    });
    _openLocalFile();
  }

  Future<void> _openLocalFile() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final file = File(widget.path);
      if (!await file.exists()) {
        throw const FileSystemException('下载文件不存在');
      }
      if (await file.length() <= 0) {
        throw const FileSystemException('下载文件为空，无法播放');
      }

      // media_kit 在 Android 使用随 media_kit_libs_video 打包的原生播放器解码 MP4。
      // Media 支持本地文件绝对路径，不需要把文件复制到公共存储目录。
      await _player.open(Media(file.path), play: true);
      await _player.setRate(_playbackSpeed.value);
      if (mounted) setState(() => _loading = false);
    } catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = error.toString();
        });
      }
    }
  }

  @override
  void dispose() {
    if (Platform.isAndroid || Platform.isIOS) {
      _pip.unregisterStateChangedObserver();
      _pip.dispose();
    }
    _playbackSpeed.dispose();
    _player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      backgroundColor: Colors.black,
      body: Center(
        child: _error != null
            ? Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.error_outline, color: Colors.white70, size: 48),
                    const SizedBox(height: 12),
                    Text(
                      '内置播放器无法打开此 MP4：\n$_error',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white),
                    ),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: _openLocalFile,
                      icon: const Icon(Icons.refresh),
                      label: const Text('重新尝试'),
                    ),
                  ],
                ),
              )
            : Stack(
                fit: StackFit.expand,
                alignment: Alignment.center,
                children: [
                  Positioned.fill(
                    child: Video(
                      controller: _controller,
                      fit: _videoFit,
                      controls: (state) {
                        if (_isDesktop) {
                          return PCPlayerControls(
                            state: state,
                            player: _player,
                            videoUrl: widget.path,
                            videoTitle: widget.title,
                            playbackSpeedListenable: _playbackSpeed,
                            onSetSpeed: _setPlaybackSpeed,
                            videoFit: _videoFit,
                            onVideoFitChanged: _setVideoFit,
                          );
                        }
                        return MobilePlayerControls(
                          player: _player,
                          state: state,
                          onControlsVisibilityChanged: (_) {},
                          onFullscreenChange: (_) {},
                          videoUrl: widget.path,
                          videoTitle: widget.title,
                          playbackSpeedListenable: _playbackSpeed,
                          onSetSpeed: _setPlaybackSpeed,
                          onEnterPipMode: _enterPipMode,
                          isPipMode: _isPipMode,
                          videoFit: _videoFit,
                          onVideoFitChanged: _setVideoFit,
                        );
                      },
                    ),
                  ),
                  if (_loading)
                    const CircularProgressIndicator(color: Colors.white),
                ],
              ),
      ),
    );
  }
}
