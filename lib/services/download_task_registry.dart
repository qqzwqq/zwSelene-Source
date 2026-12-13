import 'package:flutter/foundation.dart';

class DownloadTaskInfo {
  const DownloadTaskInfo({
    required this.id,
    required this.title,
    required this.episode,
    required this.status,
    required this.progress,
  });

  final String id;
  final String title;
  final String episode;
  final String status;
  final double progress;

  DownloadTaskInfo copyWith({String? status, double? progress}) {
    return DownloadTaskInfo(
      id: id,
      title: title,
      episode: episode,
      status: status ?? this.status,
      progress: progress ?? this.progress,
    );
  }
}

class DownloadTaskRegistry {
  static final ValueNotifier<List<DownloadTaskInfo>> tasks =
      ValueNotifier<List<DownloadTaskInfo>>(<DownloadTaskInfo>[]);

  static void start({
    required String id,
    required String title,
    required String episode,
  }) {
    tasks.value = [
      ...tasks.value,
      DownloadTaskInfo(
        id: id,
        title: title,
        episode: episode,
        status: '正在连接视频源...',
        progress: 0,
      ),
    ];
  }

  static void update(String id, {String? status, double? progress}) {
    tasks.value = tasks.value
        .map((task) => task.id == id
            ? task.copyWith(
                status: status,
                progress: progress == null
                    ? null
                    : progress.clamp(0.0, 1.0).toDouble(),
              )
            : task)
        .toList(growable: false);
  }

  static void finish(String id) {
    tasks.value = tasks.value.where((task) => task.id != id).toList();
  }

  static void fail(String id, String message) {
    tasks.value = tasks.value
        .map((task) => task.id == id
            ? task.copyWith(status: message, progress: 0)
            : task)
        .toList(growable: false);
    Future<void>.delayed(const Duration(seconds: 8), () => finish(id));
  }
}
