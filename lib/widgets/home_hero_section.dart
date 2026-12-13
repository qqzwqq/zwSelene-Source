import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../models/douban_movie.dart';
import '../models/video_info.dart';
import '../services/douban_service.dart';

/// 首页沉浸式精选推荐：全幅背景、右侧竖版海报和左侧影片资料。
class HomeHeroSection extends StatefulWidget {
  final List<VideoInfo> videos;
  final ValueChanged<VideoInfo> onTap;

  const HomeHeroSection({
    super.key,
    required this.videos,
    required this.onTap,
  });

  @override
  State<HomeHeroSection> createState() => _HomeHeroSectionState();
}

class _HomeHeroSectionState extends State<HomeHeroSection> {
  late final PageController _controller;
  Timer? _timer;
  int _index = 0;
  DoubanMovieDetails? _details;
  bool _loadingDetails = false;

  VideoInfo get _current => widget.videos[_index.clamp(0, widget.videos.length - 1)];

  @override
  void initState() {
    super.initState();
    _controller = PageController();
    _loadDetails();
    _startAutoPlay();
  }

  @override
  void didUpdateWidget(covariant HomeHeroSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.videos.length != widget.videos.length ||
        (oldWidget.videos.isNotEmpty &&
            widget.videos.isNotEmpty &&
            oldWidget.videos.first.id != widget.videos.first.id)) {
      _index = 0;
      _details = null;
      if (_controller.hasClients) _controller.jumpToPage(0);
      _loadDetails();
      _startAutoPlay();
    }
  }

  Future<void> _loadDetails() async {
    if (widget.videos.isEmpty) return;
    final video = _current;
    final id = video.doubanId;
    if (id == null || id.trim().isEmpty) {
      if (mounted) setState(() {
        _details = null;
        _loadingDetails = false;
      });
      return;
    }

    setState(() {
      _details = null;
      _loadingDetails = true;
    });
    try {
      final result = await DoubanService.getDoubanDetails(
        context,
        doubanId: id,
      );
      if (!mounted || _current.id != video.id) return;
      setState(() {
        _details = result.success ? result.data : null;
        _loadingDetails = false;
      });
    } catch (_) {
      if (!mounted || _current.id != video.id) return;
      setState(() => _loadingDetails = false);
    }
  }

  void _startAutoPlay() {
    _timer?.cancel();
    if (widget.videos.length < 2) return;
    _timer = Timer.periodic(const Duration(seconds: 7), (_) {
      if (!mounted || !_controller.hasClients) return;
      final next = (_index + 1) % widget.videos.length;
      _controller.animateToPage(
        next,
        duration: const Duration(milliseconds: 550),
        curve: Curves.easeInOutCubic,
      );
    });
  }

  void _onPageChanged(int value) {
    setState(() {
      _index = value;
      _details = null;
    });
    _loadDetails();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.videos.isEmpty) return const SizedBox.shrink();
    final width = MediaQuery.of(context).size.width;
    final isWide = width >= 700;
    final height = isWide ? 330.0 : 286.0;

    return Container(
      height: height,
      margin: EdgeInsets.fromLTRB(isWide ? 20 : 14, 8, isWide ? 20 : 14, 20),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: const Color(0xFF090C11),
        borderRadius: BorderRadius.circular(isWide ? 22 : 18),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(.24),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          PageView.builder(
            controller: _controller,
            itemCount: widget.videos.length,
            onPageChanged: _onPageChanged,
            itemBuilder: (context, index) {
              final video = widget.videos[index];
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => widget.onTap(video),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (video.cover.isNotEmpty)
                      CachedNetworkImage(
                        imageUrl: video.cover,
                        fit: BoxFit.cover,
                        alignment: Alignment.center,
                        errorWidget: (_, __, ___) =>
                            const ColoredBox(color: Color(0xFF151C25)),
                      )
                    else
                      const ColoredBox(color: Color(0xFF151C25)),
                    // 全幅海报背景叠加暗色遮罩，保证前景信息始终清晰。
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.centerLeft,
                          end: Alignment.centerRight,
                          colors: [
                            Color(0xF5080A0E),
                            Color(0xE8080A0E),
                            Color(0xA8080A0E),
                            Color(0x55080A0E),
                          ],
                          stops: [0, .43, .72, 1],
                        ),
                      ),
                    ),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.bottomCenter,
                          end: Alignment.topCenter,
                          colors: [
                            Colors.black.withOpacity(.48),
                            Colors.transparent,
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
          // 信息层与海报层叠在背景之上；小屏自动缩窄海报，避免挤压简介。
          Positioned.fill(
            child: Padding(
              padding: EdgeInsets.fromLTRB(isWide ? 28 : 18, 20, isWide ? 26 : 16, 24),
              child: Row(
                children: [
                  Expanded(
                    child: _buildMovieInfo(_current, isWide),
                  ),
                  SizedBox(width: isWide ? 22 : 12),
                  SizedBox(
                    width: isWide ? 164 : (width < 380 ? 88 : 104),
                    child: AspectRatio(
                      aspectRatio: 2 / 3,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(isWide ? 13 : 10),
                        child: DecoratedBox(
                          decoration: const BoxDecoration(color: Color(0xFF202630)),
                          child: _current.cover.isEmpty
                              ? const Icon(Icons.movie_outlined, color: Colors.white54, size: 38)
                              : CachedNetworkImage(
                                  imageUrl: _current.cover,
                                  fit: BoxFit.cover,
                                  errorWidget: (_, __, ___) => const Center(
                                    child: Icon(Icons.movie_outlined, color: Colors.white54, size: 38),
                                  ),
                                ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (widget.videos.length > 1)
            Positioned(
              left: 0,
              right: 0,
              bottom: 10,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: List.generate(
                  widget.videos.length.clamp(0, 8),
                  (index) => AnimatedContainer(
                    duration: const Duration(milliseconds: 220),
                    width: index == _index ? 20 : 6,
                    height: 6,
                    margin: const EdgeInsets.symmetric(horizontal: 3),
                    decoration: BoxDecoration(
                      color: index == _index
                          ? const Color(0xFFE64B55)
                          : Colors.white.withOpacity(.48),
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
              ),
            ),
          if (widget.videos.length > 1)
            Positioned(
              top: 12,
              right: 12,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.black.withOpacity(.38),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                  child: Text(
                    '${_index + 1} / ${widget.videos.length}',
                    style: const TextStyle(color: Colors.white70, fontSize: 10),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildMovieInfo(VideoInfo video, bool isWide) {
    final details = _details;
    final title = details?.title.trim().isNotEmpty == true
        ? details!.title
        : video.title;
    final genres = details?.genres.take(3).join(' / ') ?? '';
    final summary = details?.summary?.trim();
    final description = (summary != null && summary.isNotEmpty)
        ? summary
        : (_loadingDetails
            ? '正在加载影片简介…'
            : '精选影片推荐，点击进入详情页，查看更多介绍并选择播放源。');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 5,
          children: [
            _metaChip('为你推荐', const Color(0xFFB8323D)),
            if ((details?.rate ?? video.rate)?.isNotEmpty == true)
              _metaChip('★ ${details?.rate ?? video.rate}', const Color(0x99513F20)),
            if ((details?.year ?? video.year).isNotEmpty)
              _metaChip(details?.year ?? video.year, const Color(0x88333333)),
            if (genres.isNotEmpty)
              _metaChip(genres, const Color(0x88303D4C)),
          ],
        ),
        SizedBox(height: isWide ? 14 : 10),
        Text(
          title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: Colors.white,
            fontSize: isWide ? 27 : 19,
            height: 1.15,
            fontWeight: FontWeight.w800,
            shadows: const [Shadow(color: Colors.black54, blurRadius: 8)],
          ),
        ),
        SizedBox(height: isWide ? 11 : 8),
        Expanded(
          child: Align(
            alignment: Alignment.topLeft,
            child: Text(
              description,
              maxLines: isWide ? 4 : 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: const Color(0xFFE0E4E9),
                fontSize: isWide ? 13 : 11,
                height: 1.55,
                shadows: const [Shadow(color: Colors.black87, blurRadius: 5)],
              ),
            ),
          ),
        ),
        Row(
          children: [
            Container(
              padding: EdgeInsets.symmetric(
                horizontal: isWide ? 15 : 11,
                vertical: isWide ? 9 : 7,
              ),
              decoration: BoxDecoration(
                color: const Color(0xFFE04450),
                borderRadius: BorderRadius.circular(8),
                boxShadow: [
                  BoxShadow(color: Colors.black.withOpacity(.22), blurRadius: 8),
                ],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 18),
                  const SizedBox(width: 4),
                  Text(
                    '立即播放',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: isWide ? 13 : 11,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 9),
            Flexible(
              child: Text(
                video.sourceName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white70, fontSize: 10),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _metaChip(String text, Color color) {
    return Container(
      constraints: const BoxConstraints(maxWidth: 190),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: Colors.white.withOpacity(.08)),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 10,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
