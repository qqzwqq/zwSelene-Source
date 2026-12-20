import 'dart:io';

import 'package:dio/dio.dart';
import 'package:open_filex/open_filex.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class VersionService {
  // 使用本项目自己的发布仓库，而不是上游 MoonTechLab 仓库。
  static const String githubRepoUrl = 'https://github.com/qqzwqq/zwSelene';
  static const String githubApiUrl =
      'https://api.github.com/repos/qqzwqq/zwSelene/releases/latest';
  static const String _lastCheckKey = 'last_version_check';
  static const String _dismissedVersionKey = 'dismissed_version';

  static final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 15),
    receiveTimeout: const Duration(minutes: 5),
    headers: const {
      'Accept': 'application/vnd.github+json',
      'User-Agent': 'zwSelene',
    },
  ));

  /// 检查本项目 GitHub Releases 是否有适合当前平台的新版本。
  static Future<VersionInfo?> checkForUpdate() async {
    try {
      final packageInfo = await PackageInfo.fromPlatform();
      final response = await _dio.get(githubApiUrl);
      if (response.statusCode != 200 || response.data is! Map) return null;

      final data = Map<String, dynamic>.from(response.data as Map);
      final tagName = data['tag_name'] as String? ?? '';
      final latestVersion = tagName.replaceFirst(RegExp(r'^[vV]'), '');
      if (latestVersion.isEmpty ||
          !_isNewerVersion(packageInfo.version, latestVersion)) {
        return null;
      }

      final assets = (data['assets'] as List? ?? [])
          .whereType<Map>()
          .map((item) => ReleaseAsset.fromJson(
                Map<String, dynamic>.from(item),
              ))
          .where((asset) => asset.downloadUrl.isNotEmpty)
          .toList();

      final selectedAsset = _selectAsset(assets);
      return VersionInfo(
        currentVersion: packageInfo.version,
        latestVersion: latestVersion,
        releaseNotes: data['body'] as String? ?? '',
        releaseUrl: data['html_url'] as String? ??
            getReleaseUrl(latestVersion),
        asset: selectedAsset,
      );
    } catch (e) {
      // 更新检查失败不影响应用启动。
      print('检查版本更新失败: $e');
      return null;
    }
  }

  static Future<List<Map<String, dynamic>>> fetchReleaseHistory() async {
    final releases = <Map<String, dynamic>>[];
    for (var page = 1; ; page++) {
      final response = await _dio.get(
        '$githubRepoUrl'.replaceFirst('github.com/', 'api.github.com/repos/') + '/releases',
        queryParameters: {'per_page': 100, 'page': page},
      );
      final items = response.data as List;
      releases.addAll(items.whereType<Map>().map((item) =>
          Map<String, dynamic>.from(item)).where((item) =>
          item['draft'] != true && item['prerelease'] != true));
      if (items.length < 100) break;
    }
    return releases;
  }

  static ReleaseAsset? _selectAsset(List<ReleaseAsset> assets) {
    String? matches(String name) {
      final lower = name.toLowerCase();
      if (Platform.isAndroid && lower.endsWith('.apk')) {
        if (lower.contains('armv8') || lower.contains('arm64')) return 'arm64';
        if (lower.contains('armv7')) return 'armv7';
        if (lower.contains('universal')) return 'universal';
      } else if (Platform.isWindows && lower.endsWith('.zip')) {
        return 'windows';
      } else if (Platform.isMacOS && lower.endsWith('.dmg')) {
        return 'macos';
      } else if (Platform.isLinux &&
          (lower.endsWith('.appimage') || lower.endsWith('.tar.gz'))) {
        return 'linux';
      }
      return null;
    }

    final candidates = assets
        .map((asset) => (asset: asset, kind: matches(asset.name)))
        .where((entry) => entry.kind != null)
        .toList();

    if (Platform.isAndroid) {
      final preferred = candidates.where((e) => e.kind == 'arm64');
      if (preferred.isNotEmpty) return preferred.first.asset;
      final armv7 = candidates.where((e) => e.kind == 'armv7');
      if (armv7.isNotEmpty) return armv7.first.asset;
      final universal = candidates.where((e) => e.kind == 'universal');
      if (universal.isNotEmpty) return universal.first.asset;
    }
    return candidates.isEmpty ? null : candidates.first.asset;
  }

  /// 下载当前平台安装包，返回本地文件路径。
  static Future<String> downloadUpdate(
    VersionInfo info, {
    required void Function(int received, int total) onProgress,
  }) async {
    final asset = info.asset;
    if (asset == null) {
      throw Exception('当前版本没有适用于此设备的安装包');
    }

    final Directory directory = Platform.isAndroid
        ? await getExternalStorageDirectory() ??
            await getApplicationDocumentsDirectory()
        : await getDownloadsDirectory() ??
            await getApplicationDocumentsDirectory();
    final safeName = asset.name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final savePath = '${directory.path}/$safeName';

    await _dio.download(
      asset.downloadUrl,
      savePath,
      deleteOnError: true,
      onReceiveProgress: onProgress,
      options: Options(
        followRedirects: true,
        receiveTimeout: const Duration(minutes: 10),
      ),
    );
    return savePath;
  }

  /// Android 下载完成后调起系统安装器；桌面端打开安装包所在位置/文件。
  static Future<void> openDownloadedFile(String path) async {
    final result = await OpenFilex.open(
      path,
      type: Platform.isAndroid
          ? 'application/vnd.android.package-archive'
          : null,
    );
    if (result.type != ResultType.done) {
      throw Exception(result.message.isEmpty ? '无法打开下载文件' : result.message);
    }
  }

  static String getReleaseUrl(String version) {
    return '$githubRepoUrl/releases/tag/v$version';
  }

  static bool _isNewerVersion(String current, String latest) {
    List<int>? parse(String value) {
      final normalized = value.trim().replaceFirst(RegExp(r'^[vV]'), '');
      final parts = normalized.split('.');
      final result = <int>[];
      for (final part in parts) {
        final number = int.tryParse(part);
        if (number == null) return null;
        result.add(number);
      }
      return result;
    }

    final currentParts = parse(current);
    final latestParts = parse(latest);
    if (currentParts == null || latestParts == null) return false;

    final length = currentParts.length > latestParts.length
        ? currentParts.length
        : latestParts.length;
    for (var i = 0; i < length; i++) {
      final a = i < currentParts.length ? currentParts[i] : 0;
      final b = i < latestParts.length ? latestParts[i] : 0;
      if (b > a) return true;
      if (b < a) return false;
    }
    return false;
  }

  static Future<bool> shouldShowUpdatePrompt(String version) async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getString(_dismissedVersionKey) == version) return false;

    final lastCheck = prefs.getInt(_lastCheckKey) ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    const dayInMs = 24 * 60 * 60 * 1000;
    if (now - lastCheck < dayInMs) return false;

    await prefs.setInt(_lastCheckKey, now);
    return true;
  }

  static Future<void> dismissVersion(String version) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_dismissedVersionKey, version);
  }

  static Future<void> clearDismissedVersion() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_dismissedVersionKey);
  }
}

class ReleaseAsset {
  final String name;
  final String downloadUrl;
  final int size;

  const ReleaseAsset({
    required this.name,
    required this.downloadUrl,
    required this.size,
  });

  factory ReleaseAsset.fromJson(Map<String, dynamic> json) {
    return ReleaseAsset(
      name: json['name'] as String? ?? '',
      downloadUrl: json['browser_download_url'] as String? ?? '',
      size: json['size'] as int? ?? 0,
    );
  }
}

class VersionInfo {
  final String currentVersion;
  final String latestVersion;
  final String releaseNotes;
  final String releaseUrl;
  final ReleaseAsset? asset;

  VersionInfo({
    required this.currentVersion,
    required this.latestVersion,
    required this.releaseNotes,
    required this.releaseUrl,
    this.asset,
  });
}
