import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import '../models/video_info.dart';

/// 首页精选推荐横幅：使用现有热门电影数据，不额外请求或改变数据源。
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

  @override
  void initState() {
    super.initState();
    _controller = PageController();
    _startAutoPlay();
  }

  @override
  void didUpdateWidget(covariant HomeHeroSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.videos.length != widget.videos.length) {
      _index = 0;
      _controller.jumpToPage(0);
      _startAutoPlay();
    }
  }

  void _startAutoPlay() {
    _timer?.cancel();
    if (widget.videos.length < 2) return;
    _timer = Timer.periodic(const Duration(seconds: 6), (_) {
      if (!mounted || !_controller.hasClients) return;
      final next = (_index + 1) % widget.videos.length;
      _controller.animateToPage(
        next,
        duration: const Duration(milliseconds: 450),
        curve: Curves.easeInOut,
      );
    });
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
    final isWide = MediaQuery.of(context).size.width >= 700;

    return Container(
      height: isWide ? 280 : 220,
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 22),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: const Color(0xFF111820),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          PageView.builder(
            controller: _controller,
            itemCount: widget.videos.length,
            onPageChanged: (value) => setState(() => _index = value),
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
                            const ColoredBox(color: Color(0xFF18232D)),
                      )
                    else
                      const ColoredBox(color: Color(0xFF18232D)),
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.centerLeft,
                          end: Alignment.centerRight,
                          colors: [
                            Color(0xF0000000),
                            Color(0xB0000000),
                            Color(0x22000000),
                          ],
                          stops: [0, .58, 1],
                        ),
                      ),
                    ),
                    Positioned(
                      left: 22,
                      right: isWide ? 190 : 20,
                      bottom: 24,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFF27AE60),
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: const Text(
                              '为你推荐',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            video.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: isWide ? 26 : 21,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            [
                              if (video.year.isNotEmpty) video.year,
                              if (video.rate != null && video.rate!.isNotEmpty)
                                '★ ${video.rate}',
                              video.sourceName,
                            ].join('  ·  '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Color(0xFFD8D8D8),
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(height: 14),
                          const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.play_circle_fill,
                                  color: Colors.white, size: 21),
                              SizedBox(width: 7),
                              Text(
                                '查看详情',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
          if (widget.videos.length > 1)
            Positioned(
              right: 18,
              bottom: 14,
              child: Row(
                children: List.generate(
                  widget.videos.length.clamp(0, 8),
                  (index) => AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    width: index == _index ? 18 : 6,
                    height: 6,
                    margin: const EdgeInsets.only(left: 4),
                    decoration: BoxDecoration(
                      color: index == _index
                          ? Colors.white
                          : Colors.white.withOpacity(.45),
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
