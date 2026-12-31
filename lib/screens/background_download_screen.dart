import 'package:flutter/material.dart';
import 'package:background_downloader/background_downloader.dart';

import '../services/download_task_registry.dart';

class BackgroundDownloadScreen extends StatefulWidget {
  const BackgroundDownloadScreen({super.key});

  @override
  State<BackgroundDownloadScreen> createState() => _BackgroundDownloadScreenState();
}

class _BackgroundDownloadScreenState extends State<BackgroundDownloadScreen> {
  final _urlController = TextEditingController();
  final _nameController = TextEditingController();
  bool _starting = false;

  @override
  void dispose() {
    _urlController.dispose();
    _nameController.dispose();
    super.dispose();
  }

  String _safeFilename(String value) {
    final cleaned = value.trim().replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    return cleaned.isEmpty
        ? 'download_${DateTime.now().millisecondsSinceEpoch}.mp4'
        : cleaned;
  }

  Future<void> _addTask() async {
    final uri = Uri.tryParse(_urlController.text.trim());
    if (uri == null ||
        !uri.hasAuthority ||
        (uri.scheme != 'http' && uri.scheme != 'https')) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请输入有效的 HTTP 或 HTTPS 下载地址')),
      );
      return;
    }
    if (uri.path.toLowerCase().endsWith('.m3u8') ||
        uri.path.toLowerCase().endsWith('.mpd')) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('HLS/DASH 请继续使用原有播放器下载功能')),
      );
      return;
    }

    setState(() => _starting = true);
    try {
      final suggested =
          uri.pathSegments.isNotEmpty && uri.pathSegments.last.isNotEmpty
              ? uri.pathSegments.last
              : 'video_${DateTime.now().millisecondsSinceEpoch}.mp4';
      final filename = _safeFilename(
        _nameController.text.trim().isEmpty ? suggested : _nameController.text,
      );
      final task = DownloadTask(
        url: uri.toString(),
        filename: filename,
        baseDirectory: BaseDirectory.applicationDocuments,
        directory: 'SeleneDownloads',
        transferHints: {TransferHint.largeFile},
        retries: 3,
      );
      await FileDownloader().transfers.start(task);
      _urlController.clear();
      _nameController.clear();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已加入后台下载：$filename')),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('添加下载任务失败：$error')),
        );
      }
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  Future<void> _showAddDialog() async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('添加后台下载'),
        content: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _urlController,
                autofocus: true,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(
                  labelText: '视频直链',
                  hintText: 'https://example.com/video.mp4',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _nameController,
                decoration: const InputDecoration(
                  labelText: '保存文件名（可选）',
                  hintText: '留空时自动识别',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: _starting
                ? null
                : () async {
                    Navigator.pop(dialogContext);
                    await _addTask();
                  },
            child: const Text('开始下载'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final transfers = FileDownloader().transfers;
    return Scaffold(
      appBar: AppBar(
        title: const Text('后台下载'),
        actions: [
          IconButton(
            tooltip: '添加下载',
            onPressed: _starting ? null : _showAddDialog,
            icon: const Icon(Icons.add),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _starting ? null : _showAddDialog,
        icon: const Icon(Icons.add),
        label: const Text('添加下载'),
      ),
      body: ValueListenableBuilder<List<DownloadTaskInfo>>(
        valueListenable: DownloadTaskRegistry.tasks,
        builder: (context, playerTasks, _) =>
            ValueListenableBuilder<List<Transfer>>(
          valueListenable: transfers.notifier,
          builder: (context, transfersList, _) {
            if (playerTasks.isEmpty && transfersList.isEmpty) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.cloud_download_outlined,
                          size: 56,
                          color: Theme.of(context).colorScheme.primary),
                      const SizedBox(height: 12),
                      const Text('暂无后台下载任务'),
                      const SizedBox(height: 6),
                      const Text(
                        '播放页面选择下载后会自动加入此队列；也可以手动添加 HTTP/HTTPS 视频直链。',
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                ),
              );
            }

            return ListView(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 88),
              children: [
                if (playerTasks.isNotEmpty) ...[
                  const Padding(
                    padding: EdgeInsets.fromLTRB(4, 4, 4, 8),
                    child: Text(
                      '旧版播放器下载任务',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                  ...playerTasks.map((task) => Card(
                        child: ListTile(
                          leading: const Icon(Icons.movie_outlined),
                          title: Text(
                            '${task.title} · ${task.episode}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const SizedBox(height: 6),
                              Text(task.status),
                              const SizedBox(height: 6),
                              LinearProgressIndicator(
                                value: task.progress > 0
                                    ? task.progress.clamp(0.0, 1.0)
                                    : null,
                              ),
                            ],
                          ),
                        ),
                      )),
                ],
                if (transfersList.isNotEmpty) ...[
                  const Padding(
                    padding: EdgeInsets.fromLTRB(4, 12, 4, 8),
                    child: Text(
                      '后台下载队列（播放页面下载会自动加入）',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                  ...transfersList.map((transfer) => Card(
                        child: TransferListTile(
                          transfer: transfer,
                          showSpeed: true,
                          showPercentage: true,
                        ),
                      )),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}
