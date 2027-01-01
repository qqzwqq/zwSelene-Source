import 'package:flutter/material.dart';
import 'package:background_downloader/background_downloader.dart';

class BackgroundDownloadScreen extends StatefulWidget {
  const BackgroundDownloadScreen({super.key});

  @override
  State<BackgroundDownloadScreen> createState() =>
      _BackgroundDownloadScreenState();
}

class _BackgroundDownloadScreenState extends State<BackgroundDownloadScreen> {
  final _urlController = TextEditingController();
  final _nameController = TextEditingController();
  bool _starting = false;
  bool _restoring = true;
  bool _selectionMode = false;
  final Set<String> _selectedTaskIds = <String>{};
  String? _restoreError;

  Transfers get _transfers => FileDownloader().transfers;

  @override
  void initState() {
    super.initState();
    _restoreTransfers();
  }

  Future<void> _restoreTransfers() async {
    if (mounted) {
      setState(() {
        _restoring = true;
        _restoreError = null;
      });
    }
    try {
      await _transfers.rehydrateFromDatabase();
    } catch (error, stackTrace) {
      debugPrint('恢复后台下载任务失败: $error\n$stackTrace');
      if (mounted) setState(() => _restoreError = error.toString());
    } finally {
      if (mounted) setState(() => _restoring = false);
    }
  }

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
        allowPause: true,
      );
      await _transfers.start(task);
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

  String _statusLabel(TaskStatus status) {
    switch (status) {
      case TaskStatus.enqueued:
        return '等待下载';
      case TaskStatus.running:
        return '正在下载';
      case TaskStatus.complete:
        return '下载完成';
      case TaskStatus.failed:
        return '下载失败';
      case TaskStatus.canceled:
        return '已取消';
      case TaskStatus.notFound:
        return '资源不存在';
      case TaskStatus.paused:
        return '已暂停';
      case TaskStatus.waitingToRetry:
        return '等待重试';
      default:
        return status.name;
    }
  }

  bool _isFinalStatus(TaskStatus status) =>
      status == TaskStatus.complete ||
      status == TaskStatus.failed ||
      status == TaskStatus.canceled ||
      status == TaskStatus.notFound;

  void _toggleTaskSelection(String taskId, bool selected) {
    setState(() {
      if (selected) {
        _selectedTaskIds.add(taskId);
      } else {
        _selectedTaskIds.remove(taskId);
      }
    });
  }

  void _selectAllCompleted(List<Transfer> transfers) {
    setState(() {
      _selectedTaskIds
        ..clear()
        ..addAll(transfers
            .where((transfer) =>
                transfer.statusNotifier.value == TaskStatus.complete)
            .map((transfer) => transfer.taskId));
    });
  }

  Future<void> _removeTransfers(List<Transfer> transfers) async {
    final removable = transfers
        .where((transfer) => _isFinalStatus(transfer.statusNotifier.value))
        .toList();
    if (removable.isEmpty) return;

    final ids = removable.map((transfer) => transfer.taskId).toList();
    try {
      // transfers.remove() only removes the in-memory handle. Delete the
      // persisted TaskRecords as well, otherwise rehydrateFromDatabase()
      // restores the supposedly removed rows when this screen is reopened.
      await FileDownloader().database.deleteRecordsWithIds(ids);
      for (final transfer in removable) {
        _transfers.remove(transfer.taskId);
      }
      if (mounted) {
        setState(() => _selectedTaskIds.removeAll(ids));
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已从后台列表移除 ' + ids.length.toString() + ' 个任务')),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('移除任务记录失败：$error')),
        );
      }
    }
  }

  Future<void> _removeSelectedTransfers(List<Transfer> transfers) async {
    final selected = transfers
        .where((transfer) => _selectedTaskIds.contains(transfer.taskId))
        .toList();
    await _removeTransfers(selected);
    if (mounted && _selectedTaskIds.isEmpty) {
      setState(() => _selectionMode = false);
    }
  }

  Widget _buildTransferCard(Transfer transfer) {
    final task = transfer.task;
    final title = task.displayName.isNotEmpty ? task.displayName : task.filename;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: ValueListenableBuilder<TaskStatus>(
          valueListenable: transfer.statusNotifier,
          builder: (context, status, _) {
            return ValueListenableBuilder<double?>(
              valueListenable: transfer.progressNotifier,
              builder: (context, progress, __) {
                final normalizedProgress = progress ?? 0.0;
                final isRunning = status == TaskStatus.running;
                final isPaused = status == TaskStatus.paused;
                final isFinal = status == TaskStatus.complete ||
                    status == TaskStatus.failed ||
                    status == TaskStatus.canceled ||
                    status == TaskStatus.notFound;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (_selectionMode && _isFinalStatus(status))
                          Checkbox(
                            value: _selectedTaskIds.contains(transfer.taskId),
                            onChanged: (selected) => _toggleTaskSelection(
                              transfer.taskId,
                              selected ?? false,
                            ),
                          ),
                        Icon(
                          status == TaskStatus.complete
                              ? Icons.check_circle_outline
                              : status == TaskStatus.failed ||
                                      status == TaskStatus.notFound
                                  ? Icons.error_outline
                                  : Icons.downloading,
                          color: status == TaskStatus.complete
                              ? Colors.green
                              : Theme.of(context).colorScheme.primary,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                        ),
                        if (isRunning || isPaused)
                          IconButton(
                            tooltip: isPaused ? '继续下载' : '暂停下载',
                            icon: Icon(isPaused ? Icons.play_arrow : Icons.pause),
                            onPressed: () async {
                              try {
                                if (isPaused) { await transfer.resume(); }
                                else { await transfer.pause(); }
                              } catch (error) {
                                if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('操作失败：$error')));
                              }
                            },
                          ),
                        PopupMenuButton<String>(
                          tooltip: '任务操作',
                          onSelected: (value) async {
                            try {
                              if (value == 'pause') await transfer.pause();
                              if (value == 'resume') await transfer.resume();
                              if (value == 'cancel') await transfer.cancel();
                              if (value == 'remove') {
                                await _removeTransfers([transfer]);
                              }
                            } catch (error) {
                              if (mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text('操作失败：$error')),
                                );
                              }
                            }
                          },
                          itemBuilder: (context) => [
                            if (isRunning)
                              const PopupMenuItem(
                                value: 'pause',
                                child: Text('暂停'),
                              ),
                            if (isPaused ||
                                status == TaskStatus.failed ||
                                status == TaskStatus.canceled)
                              const PopupMenuItem(
                                value: 'resume',
                                child: Text('继续/重试'),
                              ),
                            if (!isFinal)
                              const PopupMenuItem(
                                value: 'cancel',
                                child: Text('取消任务'),
                              ),
                            if (isFinal)
                              const PopupMenuItem(
                                value: 'remove',
                                child: Text('从列表移除'),
                              ),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    LinearProgressIndicator(
                      value: status == TaskStatus.complete
                          ? 1
                          : (normalizedProgress.isFinite ? normalizedProgress.clamp(0.0, 1.0).toDouble() : 0.0),
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Expanded(child: Text(_statusLabel(status))),
                        Text('${(normalizedProgress.clamp(0.0, 1.0) * 100).toStringAsFixed(0)}%'),
                      ],
                    ),
                    if (transfer.exception != null &&
                        (status == TaskStatus.failed ||
                            status == TaskStatus.notFound)) ...[
                      const SizedBox(height: 6),
                      Text(
                        transfer.exception.toString(),
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ],
                );
              },
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_selectionMode
            ? '已选择 ' + _selectedTaskIds.length.toString() + ' 项'
            : '后台下载'),
        actions: [
          if (_selectionMode) ...[
            IconButton(
              tooltip: '全选已完成',
              onPressed: () => _selectAllCompleted(_transfers.all()),
              icon: const Icon(Icons.select_all),
            ),
            IconButton(
              tooltip: '移除所选',
              onPressed: _selectedTaskIds.isEmpty
                  ? null
                  : () => _removeSelectedTransfers(_transfers.all()),
              icon: const Icon(Icons.delete_sweep_outlined),
            ),
            IconButton(
              tooltip: '退出多选',
              onPressed: () => setState(() {
                _selectionMode = false;
                _selectedTaskIds.clear();
              }),
              icon: const Icon(Icons.close),
            ),
          ] else
            IconButton(
              tooltip: '多选清理',
              onPressed: () => setState(() => _selectionMode = true),
              icon: const Icon(Icons.checklist),
            ),
          IconButton(
            tooltip: '刷新任务',
            onPressed: _restoreTransfers,
            icon: const Icon(Icons.refresh),
          ),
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
      body: Column(
        children: [
          if (_restoreError != null)
            MaterialBanner(
              content: Text('恢复任务列表失败：$_restoreError'),
              actions: [
                TextButton(
                  onPressed: _restoreTransfers,
                  child: const Text('重试'),
                ),
              ],
            ),
          Expanded(
            child: _restoring
                ? const Center(child: CircularProgressIndicator())
                : ValueListenableBuilder<List<Transfer>>(
                    valueListenable: _transfers.notifier,
                    builder: (context, transfersList, _) {
                      if (transfersList.isEmpty) {
                        return Center(
                          child: Padding(
                            padding: const EdgeInsets.all(28),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.cloud_download_outlined,
                                  size: 56,
                                  color: Theme.of(context).colorScheme.primary,
                                ),
                                const SizedBox(height: 12),
                                const Text('暂无下载任务'),
                                const SizedBox(height: 6),
                                const Text(
                                  '播放页面发起的下载会显示在这里。也可以手动添加 HTTP/HTTPS 视频直链。',
                                  textAlign: TextAlign.center,
                                ),
                              ],
                            ),
                          ),
                        );
                      }
                      return Column(
                        children: [
                          if (_selectionMode)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      '仅可选择已结束的任务；全选已完成不会影响正在下载的任务。',
                                      style: Theme.of(context).textTheme.bodySmall,
                                    ),
                                  ),
                                  TextButton(
                                    onPressed: () => _selectAllCompleted(transfersList),
                                    child: const Text('全选已完成'),
                                  ),
                                ],
                              ),
                            ),
                          Expanded(
                            child: ListView.builder(
                              padding: const EdgeInsets.fromLTRB(12, 12, 12, 88),
                              itemCount: transfersList.length,
                              itemBuilder: (context, index) =>
                                  _buildTransferCard(transfersList[index]),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
