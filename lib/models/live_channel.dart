// 直播频道数据模型
class LiveChannel {
  final String id; // 频道ID
  final String tvgId; // TVG ID
  final String name; // 频道名称
  final String logo; // 频道图标
  final String group; // 分组名称
  final String url; // 视频源地址
  final List<String> alternateUrls;
  List<String> get urls => [url, ...alternateUrls];
  bool isFavorite; // 是否收藏

  LiveChannel({
    required this.id,
    required this.tvgId,
    required this.name,
    required this.logo,
    required this.group,
    required this.url,
    this.alternateUrls = const [],
    this.isFavorite = false,
  });

  factory LiveChannel.fromJson(Map<String, dynamic> json) {
    return LiveChannel(
      id: json['id'] as String? ?? '',
      tvgId: json['tvgId'] as String? ?? '',
      name: json['name'] as String? ?? '',
      logo: json['logo'] as String? ?? '',
      group: json['group'] as String? ?? '',
      url: json['url'] as String? ?? '',
      alternateUrls: (json['alternateUrls'] as List?)?.whereType<String>().toList() ?? const [],
      isFavorite: json['isFavorite'] as bool? ?? false,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'tvgId': tvgId,
      'name': name,
      'logo': logo,
      'group': group,
      'url': url,
      'alternateUrls': alternateUrls,
      'isFavorite': isFavorite,
    };
  }

  LiveChannel copyWith({
    String? id,
    String? tvgId,
    String? name,
    String? logo,
    String? group,
    String? url,
    List<String>? alternateUrls,
    bool? isFavorite,
  }) {
    return LiveChannel(
      id: id ?? this.id,
      tvgId: tvgId ?? this.tvgId,
      name: name ?? this.name,
      logo: logo ?? this.logo,
      group: group ?? this.group,
      url: url ?? this.url,
      alternateUrls: alternateUrls ?? this.alternateUrls,
      isFavorite: isFavorite ?? this.isFavorite,
    );
  }
}

// 直播频道分组
class LiveChannelGroup {
  final String name;
  final List<LiveChannel> channels;

  LiveChannelGroup({
    required this.name,
    required this.channels,
  });
}
