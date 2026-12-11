import 'package:flutter/material.dart';

/// 阅读页控制栏里的"加书签"按钮。
class BookmarkButton extends StatelessWidget {
  /// 当前位置是否已经有书签
  final bool isBookmarked;

  /// 图标颜色（跟随纸色主题的墨色）
  final Color color;

  /// null = 暂不可用（分页还没就绪），IconButton 会自动变灰
  final VoidCallback? onPressed;

  const BookmarkButton({
    super.key,
    required this.isBookmarked,
    required this.color,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: onPressed == null ? '页面加载中…' : (isBookmarked ? '取消书签' : '加书签'),
      onPressed: onPressed,
      color: color,
      icon: Icon(isBookmarked ? Icons.bookmark : Icons.bookmark_border),
    );
  }
}
