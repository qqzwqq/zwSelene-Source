import 'dart:io';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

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

  @override
  void initState() {
    super.initState();
    _player = Player();
    _controller = VideoController(_player);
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
                      controls: MaterialVideoControls,
                      fit: BoxFit.contain,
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
