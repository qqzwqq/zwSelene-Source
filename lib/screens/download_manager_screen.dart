import 'dart:async';
import 'dart:convert';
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
  bool _selecting = false;
  final Set<String> _selected = <String>{};
  int _validationGeneration = 0;
  bool _processing = false;
  bool _exporting = false;
  bool _postProcessingInProgress = false;
  bool _scanInProgress = false;
  bool _scanRequested = false;
  String _lastCompletedTransferSignature = '';
  String? _error;
  String? _convertingPath;
  String? _conversionMessage;
  final Set<String> _attemptedTaskIds = <String>{};
  final Map<String, String> _conversionErrors = <String, String>{};
  final Map<String, bool> _playabilityCache = <String, bool>{};
  Timer? _refreshTimer;

  // Raw HLS/DASH segments are never standalone downloads. Only the parent
  // manifest or a real video container may enter the conversion pipeline.
  static const Set<String> _sourceExtensions = {
    'm3u8', 'mpd', 'mkv', 'webm', 'mov', 'avi', 'flv',
    'mpg', 'mpeg', 'm4v', 'wmv', '3gp', 'mp4',
  };

  bool _isSegmentArtifact(String name) {
    final lower = name.toLowerCase();
    return RegExp(r'(?:^|[_-])seg(?:ment)?[_-]?\d+').hasMatch(lower) ||
        lower.endsWith('.tsj') || lower.endsWith('.m4s') ||
        lower.endsWith('.aac') || lower.endsWith('.key');
  }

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
    // Progress notifications fire repeatedly while a large file is being
    // downloaded. They must not trigger directory scans or alter file sizes
    // in the completed-download list. Refresh only when completed tasks change.
    final completed = FileDownloader().transfers.notifier.value
        .where((transfer) => transfer.statusNotifier.value == TaskStatus.complete)
        .map((transfer) => transfer.task.taskId)
        .toList()..sort();
    final signature = completed.join('|');
    if (signature == _lastCompletedTransferSignature) return;
    _lastCompletedTransferSignature = signature;
    _refreshTimer?.cancel();
    _refreshTimer = Timer(const Duration(milliseconds: 500), () {
      if (mounted) _loadFiles();
    });
  }

  Future<Directory> _downloadDirectory() async {
    final documents = await getApplicationDocumentsDirectory();
    return Directory('${documents.path}/SeleneDownloads');
  }

  Future<void> _loadFiles() async {
    if (_scanInProgress) {
      _scanRequested = true;
      return;
    }
    _scanInProgress = true;
    if (mounted && !_loading) setState(() => _error = null);
    try {
      // Render files already in the managed folder first. Importing a large
      // completed transfer or probing a decoder must never hold the page on
      // its initial spinner.
      final transfers = FileDownloader().transfers.notifier.value;
      final activeFilenames = <String>{};
      for (final transfer in transfers) {
        final status = transfer.statusNotifier.value;
        if (status == TaskStatus.running ||
            status == TaskStatus.enqueued ||
            status == TaskStatus.paused ||
            status == TaskStatus.waitingToRetry) {
          activeFilenames.add(transfer.task.filename.toLowerCase());
        }
      }

      final entries = await _collectVisibleVideoFiles(activeFilenames);
      if (!mounted) return;
      setState(() {
        _files = entries.map(_DownloadEntry.new).toList();
        _loading = false;
        _error = null;
      });

      // Copying completed files can take a long time for large videos. Do it
      // after the first render, then refresh the list when the import ends.
      unawaited(_finishCompletedDownloads(transfers));
      unawaited(_validateVisibleFiles(entries));
    } catch (error) {
      if (mounted) setState(() {
        _error = error.toString();
        _loading = false;
      });
    } finally {
      _scanInProgress = false;
      if (_scanRequested && mounted) {
        _scanRequested = false;
        unawaited(_loadFiles());
      }
    }
  }

  Future<void> _finishCompletedDownloads(List<Transfer> transfers) async {
    if (_postProcessingInProgress) return;
    _postProcessingInProgress = true;
    try {
      await _importCompletedTransferFiles(transfers);
      await _convertCompletedTransfers(transfers);
      if (mounted) await _refreshVisibleFiles();
    } catch (error) {
      debugPrint('处理已完成下载失败: $error');
    } finally {
      _postProcessingInProgress = false;
    }
  }

  Future<void> _validateVisibleFiles(List<File> candidates) async {
    final generation = ++_validationGeneration;
    final playable = <File>[];
    for (var start = 0; start < candidates.length; start += 4) {
      final batch = candidates.skip(start).take(4).toList();
      final results = await Future.wait(batch.map((file) {
        final ext = file.uri.pathSegments.last.split('.').last.toLowerCase();
        return _isPlayableVideo(file, ext);
      }));
      for (var i = 0; i < batch.length; i++) {
        if (results[i]) playable.add(batch[i]);
      }
      if (mounted) {
        setState(() => _files = playable.map(_DownloadEntry.new).toList()
          ..addAll(candidates.skip(start + batch.length)
              .map(_DownloadEntry.new)));
      }
    }
    if (mounted) setState(() => _files = playable.map(_DownloadEntry.new).toList());
  }

  Future<void> _refreshVisibleFiles() async {
    final activeFilenames = <String>{};
    for (final transfer in FileDownloader().transfers.notifier.value) {
      final status = transfer.statusNotifier.value;
      if (status == TaskStatus.running ||
          status == TaskStatus.enqueued ||
          status == TaskStatus.paused ||
          status == TaskStatus.waitingToRetry) {
        activeFilenames.add(transfer.task.filename.toLowerCase());
      }
    }

    final entries = await _collectVisibleVideoFiles(activeFilenames);
    if (mounted) {
      setState(() => _files = entries.map(_DownloadEntry.new).toList());
      // A post-import refresh must use the same validation gate as the first
      // scan; otherwise raw or incomplete files reappear in the list.
      unawaited(_validateVisibleFiles(entries));
    }
  }

  // Keep formats that MediaKit can decode. Playlist manifests are excluded;
  // transport-stream files are allowed and verified by the in-app decoder.
  static const Set<String> _visibleVideoExtensions = {
    'mp4', 'm3u8', 'mpd', 'mkv', 'webm', 'mov', 'avi', 'flv',
    'mpg', 'mpeg', 'm2v', 'm4v', 'wmv', 'asf', '3gp', '3g2',
    'ogv', 'vob',
  };

  bool _isVisibleVideoExtension(String name) {
    final lowerName = name.toLowerCase();
    if (!lowerName.contains('.')) return false;
    return _visibleVideoExtensions.contains(lowerName.split('.').last);
  }

  Future<void> _importCompletedTransferFiles(List<Transfer> transfers) async {
    final directory = await _downloadDirectory();
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    for (final transfer in transfers) {
      if (transfer.statusNotifier.value != TaskStatus.complete) continue;
      try {
        final source = await transfer.file;
        final sourceName = source.uri.pathSegments.last;
        if (!await source.exists() ||
            await source.length() == 0 ||
            _isSegmentArtifact(sourceName) ||
            !_isVisibleVideoExtension(sourceName)) {
          continue;
        }
        final sourcePath = source.absolute.path;
        final managedPath = directory.absolute.path;
        if (sourcePath == managedPath ||
            sourcePath.startsWith(managedPath + Platform.pathSeparator)) {
          continue;
        }

        final dot = sourceName.lastIndexOf('.');
        final stem = dot > 0 ? sourceName.substring(0, dot) : sourceName;
        final extension = dot > 0 ? sourceName.substring(dot) : '';
        final isHlsPlaylist = extension.toLowerCase() == '.m3u8';

        if (isHlsPlaylist) {
          // HLS playlists reference sibling segment files. Import the whole
          // task folder so relative segment URLs continue to resolve locally.
          final folderName =
              '${stem}_background_${transfer.task.taskId.hashCode.abs()}';
          final destinationDirectory = Directory('${directory.path}/$folderName');
          if (!await destinationDirectory.exists()) {
            await destinationDirectory.create(recursive: true);
            await for (final entity in source.parent.list(
              recursive: true,
              followLinks: false,
            )) {
              final relativePath = entity.path.substring(source.parent.path.length + 1);
              final targetPath = '${destinationDirectory.path}/$relativePath';
              if (entity is Directory) {
                await Directory(targetPath).create(recursive: true);
              } else if (entity is File) {
                final target = File(targetPath);
                await target.parent.create(recursive: true);
                if (!await target.exists()) await entity.copy(target.path);
              }
            }
          }
        } else {
          var destination = File('${directory.path}/$sourceName');
          if (await destination.exists()) {
            if (await destination.length() == await source.length()) continue;
            destination = File(
              '${directory.path}/${stem}_background_${transfer.task.taskId.hashCode.abs()}$extension',
            );
            if (await destination.exists() &&
                await destination.length() == await source.length()) {
              continue;
            }
          }
          await source.copy(destination.path);
        }
      } catch (error) {
        debugPrint('导入后台下载文件失败: $error');
      }
    }
  }

  Future<bool> _isPlayableVideo(File file, String extension) async {
    final stat = await file.stat();
    final cacheKey =
        '${file.path}|${stat.size}|${stat.modified.millisecondsSinceEpoch}';
    final cached = _playabilityCache[cacheKey];
    if (cached == true && extension != 'm3u8') return true;

    bool playable;
    if (extension == 'm3u8') {
      // A local HLS playlist is a single playable entry; do not probe every
      // transport-stream segment separately (that made large downloads hang).
      playable = false;
      try {
        final manifest = await file.openRead(0, stat.size < 256 * 1024 ? stat.size : 256 * 1024)
            .transform(const Utf8Decoder(allowMalformed: true))
            .join();
        final lines = manifest.split(RegExp(r'\r?\n'))
            .map((line) => line.trim())
            .where((line) => line.isNotEmpty)
            .toList();
        final hasHeader = lines.any((line) => line == '#EXTM3U');
        final hasMedia = lines.any((line) => line.startsWith('#EXTINF:'));
        final segment = lines.firstWhere(
          (line) => !line.startsWith('#') && !line.startsWith('http'),
          orElse: () => '',
        );
        if (hasHeader && hasMedia && segment.isNotEmpty) {
          final refs = lines.where((line) => !line.startsWith('#'));
          playable = lines.contains('#EXT-X-ENDLIST');
          for (final ref in refs) {
            final uri = file.absolute.uri.resolve(ref);
            if (uri.scheme != 'file' || !await File.fromUri(uri).exists() || await File.fromUri(uri).length() == 0) {
              playable = false;
              break;
            }
          }
        }
      } catch (_) {
        playable = false;
      }
    } else {
      // Keep decoder probing bounded; a single bad file must not stall the
      // whole download manager for tens of seconds.
      playable = await _canPlay(file);
    }
    _playabilityCache[cacheKey] = playable;
    if (_playabilityCache.length > 300) _playabilityCache.clear();
    return playable;
  }

  Future<List<File>> _collectVisibleVideoFiles(Set<String> activeFilenames) async {
    final directory = await _downloadDirectory();
    if (!await directory.exists()) return <File>[];

    final candidates = <File>[];
    final hlsDirectories = <String>{};
    await for (final entity in directory.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.last;
      final lowerName = name.toLowerCase();
      final extension = lowerName.contains('.') ? lowerName.split('.').last : '';
      if (!_visibleVideoExtensions.contains(extension) ||
          _isSegmentArtifact(name) ||
          lowerName.endsWith('.part') ||
          lowerName.endsWith('.converting.mp4') ||
          lowerName.startsWith('.') ||
          activeFilenames.contains(lowerName)) {
        continue;
      }
      candidates.add(entity);
      if (extension == 'm3u8') hlsDirectories.add(entity.parent.path);
    }

    // HLS segment files belong to their playlist and must not appear as
    // independent videos in the list.
    final filtered = candidates.where((file) {
      final ext = file.uri.pathSegments.last.split('.').last.toLowerCase();
      if (const {'ts', 'mts', 'm2ts'}.contains(ext) &&
          hlsDirectories.contains(file.parent.path)) {
        return false;
      }
      return true;
    }).toList();

    // Return recognized video candidates immediately. Decoder probing is
    // performed after the first frame is rendered, so a slow/broken codec
    // cannot keep the whole download manager spinning.
    final uniqueFiles = <String, File>{};
    for (final file in filtered) {
      final key = file.absolute.path.toLowerCase();
      final previous = uniqueFiles[key];
      if (previous == null ||
          (await file.lastModified()).isAfter(await previous.lastModified())) {
        uniqueFiles[key] = file;
      }
    }
    final entries = uniqueFiles.values.toList();
    entries.sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
    return entries;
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
          final sourceName = source.uri.pathSegments.last;
          if (_isSegmentArtifact(sourceName)) continue;
          final extension = sourceName.split('.').last.toLowerCase();
          if (!_sourceExtensions.contains(extension)) continue;
          _attemptedTaskIds.add(taskId);
          if (!await _isPlayableVideo(source, extension)) await _convertFile(source);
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
          .timeout(const Duration(seconds: 4));
      return await result.future.timeout(const Duration(seconds: 3),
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

  Future<void> _exportVideo(_DownloadEntry entry) async {
    if (_exporting || _processing) return;
    setState(() => _exporting = true);
    Directory? staging;
    try {
      if (!await entry.file.exists() || await entry.file.length() == 0) {
        throw StateError('视频文件不存在或为空');
      }
      final cache = await getTemporaryDirectory();
      final temp = await cache.createTemp('selene_export_');
      staging = temp;
      final copy = await entry.file.copy('${temp.path}/${entry.name}');
      final destination = await FileDownloader().moveFileToSharedStorage(
        copy.path, SharedStorage.downloads, directory: 'Selene',
      );
      if (destination == null) throw StateError('无法写入公共下载目录');
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('导出成功：$destination')),
      );
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('导出失败：$error')),
      );
    } finally {
      try { await staging?.delete(recursive: true); } catch (_) {}
      if (mounted) setState(() => _exporting = false);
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

  Future<void> _deleteSelected() async {
    final entries = _files.where((e) => _selected.contains(e.file.path)).toList();
    final confirmed = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('批量删除'), content: Text('确定删除 ${entries.length} 个视频文件？'),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')), TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('删除'))],
    ));
    if (confirmed != true || !mounted) return;
    var failed = 0;
    ++_validationGeneration;
    for (final entry in entries) {
      try { if (await entry.file.exists()) await entry.file.delete(); } catch (_) { failed++; }
    }
    if (!mounted) return;
    setState(() { _selected.clear(); _selecting = false; });
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('删除成功 ${entries.length - failed} 项，失败 $failed 项')));
    await _loadFiles();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      appBar: AppBar(
        title: Text(_selecting ? '已选择 ${_selected.length} 项' : '下载管理'),
        actions: [
          if (_selecting) ...[
            IconButton(tooltip: '全选/取消全选', icon: const Icon(Icons.select_all), onPressed: () => setState(() { if (_selected.length == _files.length) { _selected.clear(); } else { _selected.addAll(_files.map((e) => e.file.path)); } })),
            IconButton(tooltip: '批量删除', icon: const Icon(Icons.delete_sweep), onPressed: _selected.isEmpty || _processing ? null : _deleteSelected),
            IconButton(tooltip: '退出多选', icon: const Icon(Icons.close), onPressed: () => setState(() { _selecting = false; _selected.clear(); })),
          ] else
            IconButton(tooltip: '批量删除', icon: const Icon(Icons.checklist), onPressed: () => setState(() => _selecting = true)),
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
                                  leading: _selecting ? Checkbox(value: _selected.contains(entry.file.path), onChanged: (value) => setState(() { if (value == true) { _selected.add(entry.file.path); } else { _selected.remove(entry.file.path); } })) : CircleAvatar(
                                    child: Icon(entry.isMp4 ? Icons.movie : Icons.video_file_outlined),
                                  ),
                                  title: Text(entry.name, maxLines: 2, overflow: TextOverflow.ellipsis),
                                  subtitle: Text(
                                    '${_formatSize(size)} · ${modified.toLocal()}'
                                    '${entry.isMp4 ? ' · MP4 已完成' : conversionError != null ? ' · 转换失败' : ' · 原始格式'}',
                                  ),
                                  onTap: () { if (_selecting) { setState(() { if (!_selected.remove(entry.file.path)) _selected.add(entry.file.path); }); } else { _play(entry); } },
                                  trailing: _selecting ? null : Row(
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
                                      if (Platform.isAndroid && !const {'m3u8', 'mpd'}.contains(entry.extension))
                                        IconButton(
                                          tooltip: '导出视频',
                                          icon: _exporting
                                              ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                                              : const Icon(Icons.file_download_outlined),
                                          onPressed: _exporting || _processing ? null : () => _exportVideo(entry),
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
