import 'dart:io';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path_provider/path_provider.dart';

class DownloadManagerScreen extends StatefulWidget {
  const DownloadManagerScreen({super.key});

  @override
  State<DownloadManagerScreen> createState() => _DownloadManagerScreenState();
}

class _DownloadEntry {
  const _DownloadEntry(this.file);
  final File file;
  String get name => file.uri.pathSegments.last;
}

class _DownloadManagerScreenState extends State<DownloadManagerScreen> {
  List<_DownloadEntry> _files = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadFiles();
  }

  Future<Directory> _downloadDirectory() async {
    final documents = await getApplicationDocumentsDirectory();
    return Directory('${documents.path}/SeleneDownloads');
  }

  Future<void> _loadFiles() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final directory = await _downloadDirectory();
      final entries = <File>[];
      if (await directory.exists()) {
        await for (final entity in directory.list(followLinks: false)) {
          if (entity is File &&
              entity.path.toLowerCase().endsWith('.mp4') &&
              !entity.path.toLowerCase().endsWith('.part')) {
            final length = await entity.length();
            if (length > 0) entries.add(entity);
          }
        }
      }
      entries.sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
      if (mounted) setState(() => _files = entries.map(_DownloadEntry.new).toList());
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _formatSize(int bytes) {
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
    }
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024).toStringAsFixed(0)} KB';
  }

  Future<void> _play(_DownloadEntry entry) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _DownloadedVideoPlayer(file: entry.file),
      ),
    );
  }

  Future<void> _delete(_DownloadEntry entry) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除下载文件'),
        content: Text('确定删除「${entry.name}」吗？'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('删除')),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await entry.file.delete();
      await _loadFiles();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('删除失败：$error')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      appBar: AppBar(
        title: const Text('下载管理'),
        actions: [
          IconButton(
            tooltip: '刷新下载列表',
            onPressed: _loading ? null : _loadFiles,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Text('读取下载目录失败：$_error'))
              : _files.isEmpty
                  ? RefreshIndicator(
                      onRefresh: _loadFiles,
                      child: ListView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        children: const [
                          SizedBox(height: 180),
                          Icon(Icons.download_for_offline_outlined, size: 54),
                          SizedBox(height: 12),
                          Center(child: Text('还没有已完成的视频下载')),
                          SizedBox(height: 8),
                          Center(child: Text('下载完成的 MP4 会保存在应用本地目录', style: TextStyle(fontSize: 12))),
                        ],
                      ),
                    )
                  : RefreshIndicator(
                      onRefresh: _loadFiles,
                      child: ListView.separated(
                        padding: const EdgeInsets.all(12),
                        itemCount: _files.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (context, index) {
                          final entry = _files[index];
                          final size = entry.file.lengthSync();
                          final modified = entry.file.lastModifiedSync();
                          return ListTile(
                            leading: const CircleAvatar(child: Icon(Icons.movie)),
                            title: Text(entry.name, maxLines: 2, overflow: TextOverflow.ellipsis),
                            subtitle: Text('${_formatSize(size)} · ${modified.toLocal()}'),
                            onTap: () => _play(entry),
                            trailing: IconButton(
                              tooltip: '删除',
                              icon: Icon(Icons.delete_outline, color: isDark ? Colors.red[300] : Colors.red),
                              onPressed: () => _delete(entry),
                            ),
                          );
                        },
                      ),
                    ),
    );
  }
}

class _DownloadedVideoPlayer extends StatefulWidget {
  const _DownloadedVideoPlayer({required this.file});

  final File file;

  @override
  State<_DownloadedVideoPlayer> createState() => _DownloadedVideoPlayerState();
}

class _DownloadedVideoPlayerState extends State<_DownloadedVideoPlayer> {
  late final Player _player;
  late final VideoController _controller;
  String? _error;

  @override
  void initState() {
    super.initState();
    _player = Player();
    _controller = VideoController(_player);
    _openFile();
  }

  Future<void> _openFile() async {
    try {
      await _player.open(Media(widget.file.path));
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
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
      appBar: AppBar(title: Text(widget.file.uri.pathSegments.last, maxLines: 1, overflow: TextOverflow.ellipsis)),
      backgroundColor: Colors.black,
      body: Center(
        child: _error != null
            ? Padding(
                padding: const EdgeInsets.all(24),
                child: Text('无法播放此下载文件：$_error', style: const TextStyle(color: Colors.white)),
              )
            : AspectRatio(
                aspectRatio: 16 / 9,
                child: Video(controller: _controller),
              ),
      ),
    );
  }
}
