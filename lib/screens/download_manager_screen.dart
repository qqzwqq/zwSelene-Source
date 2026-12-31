import 'dart:io';

import 'package:flutter/foundation.dart';

import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';

import 'local_download_player_screen.dart';
import 'background_download_screen.dart';
import '../services/download_task_registry.dart';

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
  bool _hadActiveTasks = false;

  @override
  void initState() {
    super.initState();
    _hadActiveTasks = DownloadTaskRegistry.tasks.value.isNotEmpty;
    DownloadTaskRegistry.tasks.addListener(_onDownloadTasksChanged);
    _loadFiles();
  }

  void _onDownloadTasksChanged() {
    final hasActiveTasks = DownloadTaskRegistry.tasks.value.isNotEmpty;
    if (_hadActiveTasks && !hasActiveTasks) {
      _loadFiles();
    }
    _hadActiveTasks = hasActiveTasks;
  }

  @override
  void dispose() {
    DownloadTaskRegistry.tasks.removeListener(_onDownloadTasksChanged);
    super.dispose();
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
    if (!await entry.file.exists() || await entry.file.length() == 0) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('视频文件不存在或文件为空')),
        );
      }
      await _loadFiles();
      return;
    }

    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(
              title: Text('选择播放器'),
              subtitle: Text('选择使用 Selene 内置播放器或手机上的其他播放器'),
            ),
            ListTile(
              leading: const Icon(Icons.play_circle_outline),
              title: const Text('内置播放器'),
              onTap: () => Navigator.pop(sheetContext, 'internal'),
            ),
            ListTile(
              leading: const Icon(Icons.open_in_new),
              title: const Text('系统播放器'),
              onTap: () => Navigator.pop(sheetContext, 'system'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );

    if (!mounted || choice == null) return;
    if (choice == 'internal') {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => LocalDownloadPlayerScreen(
            path: entry.file.path,
            title: entry.name,
          ),
        ),
      );
    } else if (choice == 'system') {
      try {
        final result = await OpenFilex.open(entry.file.path, type: 'video/mp4');
        if (!mounted) return;
        if (result.type != ResultType.done) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('无法打开系统播放器：${result.message}')),
          );
        }
      } catch (error) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('调用系统播放器失败：$error')),
          );
        }
      }
    }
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
            tooltip: '后台下载任务',
            icon: const Icon(Icons.cloud_download_outlined),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const BackgroundDownloadScreen()),
            ),
          ),
          IconButton(
            tooltip: '刷新下载列表',
            onPressed: _loading ? null : _loadFiles,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: ValueListenableBuilder<List<DownloadTaskInfo>>(
        valueListenable: DownloadTaskRegistry.tasks,
        builder: (context, tasks, _) => Column(
          children: [
            if (tasks.isNotEmpty)
              Card(
                margin: const EdgeInsets.fromLTRB(12, 12, 12, 4),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Row(
                        children: [
                          Icon(Icons.downloading, color: Colors.green),
                          SizedBox(width: 8),
                          Text('正在下载', style: TextStyle(fontWeight: FontWeight.bold)),
                        ],
                      ),
                      const SizedBox(height: 8),
                      ...tasks.map((task) => Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('${task.title} · ${task.episode}', maxLines: 1, overflow: TextOverflow.ellipsis),
                            const SizedBox(height: 4),
                            Text(task.status, style: Theme.of(context).textTheme.bodySmall),
                            const SizedBox(height: 4),
                            LinearProgressIndicator(
                              value: task.progress > 0 ? task.progress.clamp(0.0, 1.0) : null,
                            ),
                          ],
                        ),
                      )),
                    ],
                  ),
                ),
              ),
            Expanded(
              child: _loading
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
                                    trailing: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        IconButton(
                                          tooltip: '播放',
                                          icon: const Icon(Icons.play_circle_outline),
                                          onPressed: () => _play(entry),
                                        ),
                                        IconButton(
                                          tooltip: '删除',
                                          icon: Icon(Icons.delete_outline, color: isDark ? Colors.red[300] : Colors.red),
                                          onPressed: () => _delete(entry),
                                        ),
                                      ],
                                    ),
                                  );
                                },
                              ),
                            ),
            ),
          ],
        ),
      ),
    );
  }
}
