import 'dart:async';
import 'dart:convert';

import 'package:background_downloader/background_downloader.dart';
import 'package:http/http.dart' as http;

/// Background download source validation and failover.
/// Candidate URLs are stored in Task.metaData so failover survives app restarts.
class DownloadSourceFailover {
  static const String metadataKey = 'seleneDownloadFailoverV1';

  static Map<String, String> headersFor(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return const {};
    return {
      'User-Agent':
          'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
      'Accept': '*/*',
      'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
      'Referer': uri.replace(path: '/', query: '', fragment: '').toString(),
      'Origin': uri.origin,
    };
  }

  /// Validate a URL with a bounded Range GET. Does not download the full video.
  static Future<bool> isSourceValid(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !uri.hasAuthority ||
        (uri.scheme != 'http' && uri.scheme != 'https')) {
      return false;
    }
    final client = http.Client();
    try {
      final request = http.Request('GET', uri)
        ..headers.addAll(headersFor(url))
        ..headers['Range'] = 'bytes=0-16383';
      final response = await client.send(request).timeout(
        const Duration(seconds: 9),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return false;
      }
      final contentType = response.headers['content-type']?.toLowerCase() ?? '';
      if (contentType.contains('text/html')) return false;
      final iterator = StreamIterator<List<int>>(response.stream);
      final bytes = <int>[];
      try {
        while (bytes.length < 16384 &&
            await iterator.moveNext().timeout(const Duration(seconds: 4))) {
          bytes.addAll(iterator.current);
        }
      } finally {
        await iterator.cancel();
      }
      final sample = utf8.decode(bytes, allowMalformed: true);
      final trimmed = sample.trimLeft().toLowerCase();
      if (sample.contains('#EXTM3U')) return true;
      if (sample.contains('<MPD') || sample.contains(':MPD')) return true;
      if (trimmed.startsWith('<!doctype html') || trimmed.startsWith('<html')) {
        return false;
      }
      return bytes.isNotEmpty || response.statusCode == 204;
    } catch (_) {
      return false;
    } finally {
      client.close();
    }
  }

  /// Called centrally after the downloader has exhausted its own retries.
  static void onTaskStatus(TaskStatusUpdate update) {
    if (update.status != TaskStatus.failed &&
        update.status != TaskStatus.notFound) {
      return;
    }
    unawaited(_tryNextSource(update.task));
  }

  static Future<void> _tryNextSource(Task failedTask) async {
    Map<String, dynamic> metadata;
    try {
      final decoded = jsonDecode(failedTask.metaData);
      if (decoded is! Map<String, dynamic> ||
          decoded['kind'] != metadataKey) {
        return;
      }
      metadata = decoded;
    } catch (_) {
      return;
    }

    final candidates = metadata['candidates'];
    var nextIndex = (metadata['nextIndex'] as num?)?.toInt() ?? 0;
    if (candidates is! List) return;

    while (nextIndex < candidates.length) {
      final candidate = candidates[nextIndex];
      final attemptedIndex = nextIndex++;
      if (candidate is! Map) continue;
      final url = candidate['url']?.toString() ?? '';
      if (!await isSourceValid(url)) continue;

      final nextMetadata = <String, dynamic>{
        ...metadata,
        'nextIndex': nextIndex,
      };
      final taskJson = Map<String, dynamic>.from(failedTask.toJson())
        ..remove('taskId')
        ..['url'] = url
        ..['headers'] = headersFor(url)
        ..['metaData'] = jsonEncode(nextMetadata)
        ..remove('retriesRemaining');

      try {
        final nextTask = Task.createFromJson(taskJson);
        final enqueued = await FileDownloader().enqueue(nextTask);
        if (enqueued) return;
      } catch (_) {
        // Try the next candidate if this task type cannot be reconstructed.
      }
      // Continue to the next URL; each candidate is consumed at most once.
      metadata['nextIndex'] = attemptedIndex + 1;
    }
  }

  static String metadataFor(List<String> candidateUrls, {int nextIndex = 0}) {
    return jsonEncode({
      'kind': metadataKey,
      'nextIndex': nextIndex,
      'candidates': candidateUrls.map((url) => {'url': url}).toList(),
    });
  }
}
