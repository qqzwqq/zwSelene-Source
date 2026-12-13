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

  @override
  void initState() {
    super.initState();
    _player = Player();
    _controller = VideoController(_player);
    _player.open(Media(widget.path));
  }

  @override
  void dispose() {
    _player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis)),
      backgroundColor: Colors.black,
      body: Center(
        child: Video(
          controller: _controller,
          controls: MaterialVideoControls,
          fit: BoxFit.contain,
        ),
      ),
    );
  }
}
