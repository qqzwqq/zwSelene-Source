import 'package:flutter/material.dart';

class PlayerInfoButton extends StatelessWidget {
  final String engine;
  final double iconSize;
  final String fallbackStatus;

  const PlayerInfoButton({
    super.key,
    required this.engine,
    required this.iconSize,
    this.fallbackStatus = '未发生回退',
  });

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: '播放器信息',
      padding: const EdgeInsets.all(8),
      constraints: const BoxConstraints(),
      icon: Icon(Icons.info_outline, color: Colors.white, size: iconSize),
      onPressed: () {
        showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('播放器信息'),
            content: Text('当前播放器：$engine\n回退状态：$fallbackStatus'),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('关闭'),
              ),
            ],
          ),
        );
      },
    );
  }
}
