import 'package:flutter/material.dart';
import '../models/douban_movie.dart';
import '../models/play_record.dart';
import '../services/douban_service.dart';
import 'home_hero_section.dart';

/// 首页精选推荐，独立于热门电影列表，显示在继续观看上方。
class HomeFeaturedSection extends StatefulWidget {
  final ValueChanged<PlayRecord>? onVideoTap;

  const HomeFeaturedSection({super.key, this.onVideoTap});

  @override
  State<HomeFeaturedSection> createState() => _HomeFeaturedSectionState();

  static Future<void> refresh() async {
    await _HomeFeaturedSectionState._currentInstance?._loadRecommendations();
  }
}

class _HomeFeaturedSectionState extends State<HomeFeaturedSection> {
  static _HomeFeaturedSectionState? _currentInstance;

  List<DoubanMovie> _movies = [];
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _currentInstance = this;
    _loadRecommendations();
  }

  Future<void> _loadRecommendations() async {
    if (!mounted) return;
    setState(() => _isLoading = true);
    try {
      final result = await DoubanService.getHotMovies(context);
      if (!mounted) return;
      setState(() {
        _movies = result.success ? (result.data ?? []) : [];
        _isLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _isLoading = false);
    }
  }

  @override
  void dispose() {
    if (_currentInstance == this) _currentInstance = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading || _movies.isEmpty) return const SizedBox.shrink();

    final videos = _movies.map((movie) => movie.toVideoInfo()).take(6).toList();
    return HomeHeroSection(
      videos: videos,
      onTap: (videoInfo) {
        widget.onVideoTap?.call(
          PlayRecord(
            id: videoInfo.id,
            source: videoInfo.source,
            title: videoInfo.title,
            sourceName: videoInfo.sourceName,
            year: videoInfo.year,
            cover: videoInfo.cover,
            index: videoInfo.index,
            totalEpisodes: videoInfo.totalEpisodes,
            playTime: videoInfo.playTime,
            totalTime: videoInfo.totalTime,
            saveTime: videoInfo.saveTime,
            searchTitle: videoInfo.searchTitle,
          ),
        );
      },
    );
  }
}
