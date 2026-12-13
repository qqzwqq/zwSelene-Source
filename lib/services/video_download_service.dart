import 'dart:async';
import 'dart:io';

import 'package:ffmpeg_kit_flutter_new_https/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_https/return_code.dart';
import 'package:path_provider/path_provider.dart';
import 'package:flutter_background/flutter_background.dart';

/// Downloads an HTTP(S) video source and remuxes HLS streams into a real MP4.
class VideoDownloadService {
  static Future<String> download({
    required String url,
    required String title,
    required String episode,
    required Duration duration,
    Map<String, String>? headers,
    void Function(double progress)? onProgress,
    void Function(String status)? onStatus,
  }) async {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !uri.hasScheme ||
        (uri.scheme != 'http' && uri.scheme != 'https')) {
      throw const FormatException('视频地址不是有效的 HTTP/HTTPS 地址');
    }

    final documents = await getApplicationDocumentsDirectory();
    final directory = Directory('${documents.path}/SeleneDownloads');
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }

    final safeTitle = _safeFileName(title);
    final safeEpisode = _safeFileName(episode);
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final output = File(
      '${directory.path}/${safeTitle}_${safeEpisode}_$timestamp.mp4',
    );
    // 先写入临时文件，只有完整封装成功后才显示为已完成下载。
    final temporaryOutput = File('${output.path}.part');

    // FFmpeg 使用独立网络栈，不能假设它会自动继承播放器的浏览器请求头。
    // 默认模拟常见浏览器请求；调用方提供的源站请求头优先级更高。
    final requestHeaders = <String, String>{
      'User-Agent':
          'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
      'Accept': '*/*',
      'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
      'Referer': uri.replace(path: '/', query: null, fragment: null).toString(),
      'Origin': uri.origin,
      ...?headers,
    };
    final headerBlock = requestHeaders.entries
        .map((entry) => '${entry.key}: ${entry.value}\\r\\n')
        .join();

    final command = StringBuffer()
      ..write('-y ')
      ..write('-protocol_whitelist "file,http,https,tcp,tls,crypto,data" ')
      ..write('-rw_timeout 15000000 ')
      ..write('-headers "${_escapeDoubleQuotes(headerBlock)}" ');
    command
      ..write('-allowed_extensions ALL ')
      ..write('-i "${_escapeDoubleQuotes(url)}" ')
      ..write('-map 0:v:0? -map 0:a? ')
      ..write('-c:v copy -c:a aac -b:a 192k -movflags +faststart -f mp4 ')
      ..write('"${_escapeDoubleQuotes(temporaryOutput.path)}"');

    var backgroundExecutionEnabled = false;
    if (Platform.isAndroid) {
      final initialized = await FlutterBackground.initialize(
        androidConfig: const FlutterBackgroundAndroidConfig(
          notificationTitle: 'Selene 视频下载',
          notificationText: '下载任务正在后台运行',
          notificationImportance: AndroidNotificationImportance.normal,
          notificationIcon: AndroidResource(name: 'ic_launcher', defType: 'mipmap'),
        ),
      );
      if (!initialized) {
        throw StateError('无法启动后台下载服务，请检查通知权限');
      }
      backgroundExecutionEnabled =
          await FlutterBackground.enableBackgroundExecution();
      if (!backgroundExecutionEnabled) {
        throw StateError('无法保持后台下载，请检查系统后台运行权限');
      }
    }

    final completer = Completer<String>();
    var totalDurationMs = duration.inMilliseconds;
    onStatus?.call('正在连接视频源...');
    final session = await FFmpegKit.executeAsync(
      command.toString(),
      (session) async {
        final returnCode = await session.getReturnCode();
        if (ReturnCode.isSuccess(returnCode)) {
          if (await temporaryOutput.exists() && await temporaryOutput.length() > 0) {
            // 原子重命名，下载管理只会看到完整文件。
            if (await output.exists()) await output.delete();
            final completedFile = await temporaryOutput.rename(output.path);
            onProgress?.call(1);
            onStatus?.call('MP4 封装完成');
            if (!completer.isCompleted) {
              completer.complete(completedFile.path);
            }
          } else if (!completer.isCompleted) {
            completer.completeError(StateError('下载结束但 MP4 文件为空'));
          }
        } else if (!completer.isCompleted) {
          final logs = await session.getLogs();
          final diagnostic = logs
              .map((log) => log.getMessage())
              .where((message) => message.trim().isNotEmpty)
              .join('\n');
          final lower = diagnostic.toLowerCase();
          final message = lower.contains('403') || lower.contains('401')
              ? '视频源拒绝下载（HTTP 401/403），可能存在防盗链或登录限制'
              : lower.contains('timed out') || lower.contains('timeout')
                  ? '连接视频源超时，请更换线路后重试'
                  : '视频源无法转换为 MP4，可能是地址过期、格式不支持或 DRM 加密';
          completer.completeError(StateError(message));
        }
      },
      (log) {
        final message = log.getMessage().trim();
        if (message.isEmpty) return;
        final lower = message.toLowerCase();
        final durationMatch = RegExp(r'Duration:\s*(\d{2}):(\d{2}):(\d{2}(?:\.\d+)?)').firstMatch(message);
        if (durationMatch != null && totalDurationMs <= 0) {
          final hours = int.tryParse(durationMatch.group(1)!) ?? 0;
          final minutes = int.tryParse(durationMatch.group(2)!) ?? 0;
          final seconds = double.tryParse(durationMatch.group(3)!) ?? 0;
          totalDurationMs = ((hours * 3600 + minutes * 60 + seconds) * 1000).round();
        }
        if (lower.contains('opening') || lower.contains('http')) {
          onStatus?.call('正在连接视频源...');
        } else if (lower.contains('input #') ||
            lower.contains('stream #') ||
            lower.contains('duration:')) {
          onStatus?.call('已连接，正在读取视频信息...');
        } else if (lower.contains('frame=') ||
            lower.contains('size=') ||
            lower.contains('muxing')) {
          onStatus?.call('正在下载并封装 MP4...');
        } else if (lower.contains('error') || lower.contains('failed')) {
          onStatus?.call('视频源处理遇到问题，正在确认结果...');
        }
      },
      (statistics) {
        onStatus?.call('正在下载并封装 MP4...');
        if (totalDurationMs > 0) {
          final elapsed = statistics.getTime().toDouble();
          final value = (elapsed / totalDurationMs).clamp(0.0, 0.99).toDouble();
          onProgress?.call(value);
        }
      },
    );

    try {
      return await completer.future.timeout(
        const Duration(minutes: 10),
        onTimeout: () {
          final sessionId = session.getSessionId();
          FFmpegKit.cancel(sessionId);
          throw TimeoutException('下载超过 10 分钟仍未完成，请更换视频线路重试');
        },
      );
    } catch (_) {
      if (await temporaryOutput.exists()) {
        await temporaryOutput.delete();
      }
      rethrow;
    } finally {
      if (backgroundExecutionEnabled &&
          FlutterBackground.isBackgroundExecutionEnabled) {
        await FlutterBackground.disableBackgroundExecution();
      }
    }
  }

  static String _safeFileName(String value) {
    final cleaned = value
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
        .replaceAll(RegExp(r'\\s+'), ' ')
        .trim();
    return cleaned.isEmpty
        ? 'Selene'
        : cleaned.substring(0, cleaned.length > 80 ? 80 : cleaned.length);
  }

  static String _escapeDoubleQuotes(String value) =>
      value.replaceAll('"', r'\\"');
}
