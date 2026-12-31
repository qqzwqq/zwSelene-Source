import 'dart:async';
import 'dart:io';
import 'package:media_kit/media_kit.dart';

import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:ffmpeg_kit_flutter_new_https/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_https/return_code.dart';

import 'local_download_player_screen.dart';
import 'background_download_screen.dart';

class DownloadManagerScreen extends StatefulWidget {
  const DownloadManagerScreen({super.key});

  @override
  State<DownloadManagerScreen> createState() => _DownloadManagerScreenState();
}

class _DownloadEntry {
  const _DownloadEntry(this.file);
  final File file;
  String get name => file.uri.pathSegments.last;
  String get extension => name.contains('.') ? name.split('.').last.toLowerCase() : '';
  bool get isMp4 => extension == 'mp4';
}

class _DownloadManagerScreenState extends State<DownloadManagerScreen> {
  List<_DownloadEntry> _files = [];
  bool _loading = true;
  bool _processing = false;
  String? _error;
  String? _convertingPath;
  String? _conversionMessage;
  final Set<String> _attemptedTaskIds = <String>{};
  final Map<String, String> _conversionErrors = <String, String>{};
  Timer? _refreshTimer;

  static const Set<String> _sourceExtensions = {
    'm3u8', 'mpd', 'mkv', 'webm', 'mov', 'avi', 'ts', 'flv',
    'mpg', 'mpeg', 'm4v', 'wmv', '3gp', 'bin', 'mp4',
  };

  @override
  void initState() {
    super.initState();
    FileDownloader().transfers.notifier.addListener(_onTransfersChanged);
    _loadFiles();
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    FileDownloader().transfers.notifier.removeListener(_onTransfersChanged);
    super.dispose();
  }

  void _onTransfersChanged() {
    _refreshTimer?.cancel();
    _refreshTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted) _loadFiles();
    });
  }

  Future<Directory> _downloadDirectory() async {
    final documents = await getApplicationDocumentsDirectory();
    return Directory('${documents.path}/SeleneDownloads');
  }

  Future<void> _loadFiles() async {
    if (_processing) return;
    if (mounted && !_loading) setState(() => _error = null);
    try {
      final completedPaths = <String>{};
      final activeFilenames = <String>{};
      final transfers = FileDownloader().transfers.notifier.value;
      for (final transfer in transfers) {
        final status = transfer.statusNotifier.value;
        if (status == TaskStatus.complete) {
          try {
            final file = await transfer.file;
            if (await file.exists() && await file.length() > 0) {
              completedPaths.add(file.absolute.path);
            }
          } catch (_) {
            // A completed task may have been cleaned up by the downloader.
          }
        } else if (status == TaskStatus.running ||
            status == TaskStatus.enqueued ||
            status == TaskStatus.paused ||
            status == TaskStatus.waitingToRetry) {
          activeFilenames.add(transfer.task.filename.toLowerCase());
        }
      }

      final directory = await _downloadDirectory();
      final entries = <File>[];
      if (await directory.exists()) {
        await for (final entity in directory.list(recursive: true, followLinks: false)) {
          if (entity is! File || entity.path.endsWith('.part') || entity.path.endsWith('.converting.mp4')) continue;
          final extension = entity.uri.pathSegments.last.split('.').last.toLowerCase();
          final isLegacyMp4 = extension == 'mp4';
          final isActive = activeFilenames.contains(entity.uri.pathSegments.last.toLowerCase());
          final isCompletedSource = completedPaths.contains(entity.absolute.path) &&
              _sourceExtensions.contains(extension);
          if (isActive || (!isLegacyMp4 && !isCompletedSource)) continue;
          final length = await entity.length();
          if (length > 0) entries.add(entity);
        }
      }
      entries.sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
      if (mounted) setState(() {
        _files = entries.map(_DownloadEntry.new).toList();
        _loading = false;
      });

      // Only completed background tasks are handed to FFmpeg. In-progress
      // files never enter the conversion pipeline.
      await _convertCompletedTransfers(transfers);
      if (mounted) await _refreshVisibleFiles();
    } catch (error) {
      if (mounted) setState(() {
        _error = error.toString();
        _loading = false;
      });
    }
  }

  Future<void> _refreshVisibleFiles() async {
    final directory = await _downloadDirectory();
    final completedPaths = <String>{};
    final activeFilenames = <String>{};
    for (final transfer in FileDownloader().transfers.notifier.value) {
      final status = transfer.statusNotifier.value;
      if (status == TaskStatus.complete) {
        try {
          final file = await transfer.file;
          if (await file.exists()) completedPaths.add(file.absolute.path);
        } catch (_) {}
      } else if (status == TaskStatus.running ||
          status == TaskStatus.enqueued ||
          status == TaskStatus.paused ||
          status == TaskStatus.waitingToRetry) {
        activeFilenames.add(transfer.task.filename.toLowerCase());
      }
    }

    final entries = <File>[];
    if (await directory.exists()) {
      await for (final entity in directory.list(recursive: true, followLinks: false)) {
        if (entity is! File || entity.path.endsWith('.part')) continue;
        final extension = entity.uri.pathSegments.last.split('.').last.toLowerCase();
        if (!_sourceExtensions.contains(extension)) continue;
        final isActive = activeFilenames.contains(entity.uri.pathSegments.last.toLowerCase());
        final isCompletedSource = completedPaths.contains(entity.absolute.path);
        // Keep legacy/final MP4s visible, but never expose a still-running task's file.
        if (isActive || (extension != 'mp4' && !isCompletedSource)) continue;
        final length = await entity.length();
        if (length > 0) entries.add(entity);
      }
    }
    entries.sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
    if (mounted) setState(() => _files = entries.map(_DownloadEntry.new).toList());
  }

  Future<void> _convertCompletedTransfers(List<Transfer> transfers) async {
    if (_processing) return;
    _processing = true;
    try {
      for (final transfer in transfers) {
        if (transfer.statusNotifier.value != TaskStatus.complete) continue;
        final taskId = transfer.task.taskId;
        if (_attemptedTaskIds.contains(taskId)) continue;
        File? source;
        try {
          source = await transfer.file;
          if (!await source.exists() || await source.length() == 0) continue;
          final extension = source.uri.pathSegments.last.split('.').last.toLowerCase();
          if (!_sourceExtensions.contains(extension)) continue;
          _attemptedTaskIds.add(taskId);
          if (!await _canPlay(source)) await _convertFile(source);
        } catch (error) {
          if (source != null) _conversionErrors[source.path] = error.toString();
        }
      }
    } finally {
      _processing = false;
    }
  }

  Future<bool> _canPlay(File file) async {
    final player = Player();
    final result = Completer<bool>();
    final errors = player.stream.error.listen((error) {
      if (error.isNotEmpty && !result.isCompleted) result.complete(false);
    });
    final positions = player.stream.position.listen((position) {
      if (position.inMilliseconds >= 500 && !result.isCompleted) {
        result.complete(true);
      }
    });
    try {
      await player.setVolume(0);
      await player.open(Media(file.path), play: true)
          .timeout(const Duration(seconds: 15));
      return await result.future.timeout(const Duration(seconds: 15),
          onTimeout: () => false);
    } catch (_) {
      return false;
    } finally {
      await positions.cancel();
      await errors.cancel();
      await player.dispose();
    }
  }

  String _quote(String value) => '"${value.replaceAll('"', r'\\"')}"';

  Future<void> _convertFile(File source) async {
    if (!await source.exists()) return;
    final sourceName = source.uri.pathSegments.last;
    final baseName = sourceName.contains('.')
        ? sourceName.substring(0, sourceName.lastIndexOf('.'))
        : sourceName;
    final output = File('${source.parent.path}/$baseName.mp4');
    final temporary = File('${source.parent.path}/$baseName.converting.mp4');
    if (mounted) setState(() {
      _convertingPath = source.path;
      _conversionMessage = '正在转换：$sourceName';
      _conversionErrors.remove(source.path);
    });

    try {
      if (await temporary.exists()) await temporary.delete();
      final inputOptions = sourceName.toLowerCase().endsWith('.m3u8') ||
              sourceName.toLowerCase().endsWith('.mpd')
          ? '-protocol_whitelist "file,crypto,data" -allowed_extensions ALL '
          : '';
      var command = '-y $inputOptions-i ${_quote(source.path)} '
          '-map 0:v:0 -map 0:a? -c:v copy -c:a aac -b:a 192k '
          '-movflags +faststart -f mp4 ${_quote(temporary.path)}';
      var session = await FFmpegKit.execute(command);
      var code = await session.getReturnCode();

      // Retry with a broadly supported MPEG-4 video encoder when the source
      // codec cannot be copied into an MP4 container.
      if (!ReturnCode.isSuccess(code) || !await temporary.exists() || !await _canPlay(temporary)) {
        if (await temporary.exists()) await temporary.delete();
        command = '-y $inputOptions-i ${_quote(source.path)} '
            '-map 0:v:0 -map 0:a? -c:v mpeg4 -q:v 3 -c:a aac -b:a 192k '
            '-movflags +faststart -f mp4 ${_quote(temporary.path)}';
        session = await FFmpegKit.execute(command);
        code = await session.getReturnCode();
      }

      if (!ReturnCode.isSuccess(code) ||
          !await temporary.exists() ||
          await temporary.length() == 0 || !await _canPlay(temporary)) {
        final logs = await session.getLogs();
        final diagnostic = logs.map((log) => log.getMessage()).join('\n');
        throw StateError(diagnostic.isEmpty ? 'FFmpeg 转换失败' : 'MP4 转换失败：${diagnostic.split('\n').take(3).join(' ')}');
      }

      if (source.path != output.path && await output.exists()) {
        throw StateError('目标 MP4 已存在，请先重命名或删除');
      }
      if (source.path == output.path) {
        throw StateError('原 MP4 无法播放，保留原文件以避免覆盖');
      }
      await temporary.rename(output.path);

      // Delete the downloaded source and HLS/DASH sidecar segments only after
      // the MP4 has been verified and atomically moved into place.
      if (source.path != output.path && await source.exists()) {
        await source.delete();
      }
      if (source.parent.path.contains('/source_') ||
          source.parent.path.contains('\\source_')) {
        if (await source.parent.exists()) {
          await for (final item in source.parent.list()) {
            if (item is File && item.path != output.path) await item.delete();
          }
        }
      }
      _conversionErrors.remove(source.path);
    } catch (error) {
      if (await temporary.exists()) await temporary.delete();
      _conversionErrors[source.path] = error.toString();
      rethrow;
    } finally {
      if (mounted) setState(() {
        _convertingPath = null;
        _conversionMessage = null;
      });
    }
  }

  Future<void> _retryConversion(_DownloadEntry entry) async {
    if (_processing) return;
    _processing = true;
    try {
      await _convertFile(entry.file);
      await _refreshVisibleFiles();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('转换失败：$error')),
        );
      }
    } finally {
      _processing = false;
      if (mounted) setState(() {});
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
        final result = await OpenFilex.open(entry.file.path, type: entry.isMp4 ? 'video/mp4' : null);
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
            onPressed: () async {
              await Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const BackgroundDownloadScreen()),
              );
              if (mounted) await _loadFiles();
            },
          ),
          IconButton(
            tooltip: '刷新下载列表',
            onPressed: _loading ? null : _loadFiles,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_convertingPath != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_conversionMessage ?? '正在转换 MP4'),
                  const SizedBox(height: 6),
                  const LinearProgressIndicator(),
                ],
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
                                Center(child: Text('下载完成后自动检测播放兼容性', style: TextStyle(fontSize: 12))),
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
                                final isConverting = _convertingPath == entry.file.path;
                                final conversionError = _conversionErrors[entry.file.path];
                                return ListTile(
                                  leading: CircleAvatar(
                                    child: Icon(entry.isMp4 ? Icons.movie : Icons.video_file_outlined),
                                  ),
                                  title: Text(entry.name, maxLines: 2, overflow: TextOverflow.ellipsis),
                                  subtitle: Text(
                                    '${_formatSize(size)} · ${modified.toLocal()}'
                                    '${entry.isMp4 ? ' · MP4 已完成' : conversionError != null ? ' · 转换失败' : ' · 原始格式'}',
                                  ),
                                  onTap: () => _play(entry),
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (!entry.isMp4)
                                        IconButton(
                                          tooltip: isConverting ? '正在转换' : '转换为 MP4',
                                          icon: isConverting
                                              ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))
                                              : const Icon(Icons.sync),
                                          onPressed: _processing || isConverting ? null : () => _retryConversion(entry),
                                        ),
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
    );
  }
}
