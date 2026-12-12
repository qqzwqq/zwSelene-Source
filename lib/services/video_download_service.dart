import 'dart:async';
import 'dart:io';

import 'package:ffmpeg_kit_flutter_new_https/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_https/return_code.dart';
import 'package:path_provider/path_provider.dart';

/// Downloads an HTTP(S) video source and remuxes HLS streams into a real MP4.
class VideoDownloadService {
  static Future<String> download({
    required String url,
    required String title,
    required String episode,
    required Duration duration,
    Map<String, String>? headers,
    void Function(double progress)? onProgress,
  }) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme ||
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
    final output = File('${directory.path}/${safeTitle}_${safeEpisode}_$timestamp.mp4');

    final command = StringBuffer()
      ..write('-y ')
      ..write('-protocol_whitelist "file,http,https,tcp,tls,crypto,data" ');
    if (headers != null && headers.isNotEmpty) {
      final headerBlock = headers.entries
          .map((entry) => '${entry.key}: ${entry.value}\\r\\n')
          .join();
      command
        ..write('-headers "${_escapeDoubleQuotes(headerBlock)}" ');
    }
    command
      ..write('-allowed_extensions ALL ')
      ..write('-i "${_escapeDoubleQuotes(url)}" ')
      ..write('-map 0:v:0? -map 0:a? ')
      ..write('-c copy -movflags +faststart -f mp4 ')
      ..write('"${_escapeDoubleQuotes(output.path)}"');

    final completer = Completer<String>();
    await FFmpegKit.executeAsync(
      command.toString(),
      (session) async {
        final returnCode = await session.getReturnCode();
        if (ReturnCode.isSuccess(returnCode)) {
          if (await output.exists() && await output.length() > 0) {
            onProgress?.call(1);
            if (!completer.isCompleted) completer.complete(output.path);
          } else if (!completer.isCompleted) {
            completer.completeError(StateError('下载结束但 MP4 文件为空'));
          }
        } else if (!completer.isCompleted) {
          final logs = await session.getLogs();
          final details = logs
              .map((log) => log.getMessage())
              .where((message) => message.trim().isNotEmpty)
              .toList();
          final diagnostic = details.isEmpty ? '' : details.last;
          completer.completeError(
            StateError(diagnostic.contains('403') || diagnostic.contains('401')
                ? '视频源拒绝下载（HTTP 401/403），可能存在防盗链或登录限制'
                : '视频源无法转换为 MP4，可能是地址过期、格式不支持或 DRM 加密'),
          );
        }
      },
      null,
      (statistics) {
        if (duration > Duration.zero) {
          final elapsed = statistics.getTime().toDouble();
          final value = (elapsed / duration.inMilliseconds)
              .clamp(0.0, 0.99)
              .toDouble();
          onProgress?.call(value);
        }
      },
    );

    try {
      return await completer.future;
    } catch (_) {
      if (await output.exists()) {
        await output.delete();
      }
      rethrow;
    }
  }

  static String _safeFileName(String value) {
    final cleaned = value
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return cleaned.isEmpty ? 'Selene' : cleaned.substring(0, cleaned.length > 80 ? 80 : cleaned.length);
  }

  static String _escapeDoubleQuotes(String value) =>
      value.replaceAll('"', r'\"');
}
