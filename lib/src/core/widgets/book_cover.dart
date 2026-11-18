import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/cover_file_provider.dart';

/// 封面组件：负责「拿到文件就显示图片，拿不到就显示占位图」。
///
/// 父级负责用 ClipRRect / Container 做圆角裁剪。
class BookCover extends ConsumerWidget {
  final String? relativePath;
  final BorderRadius radius;
  final bool enableBorder;
  final int cacheHeight;

  /// 解码高度。封面在手机上最多显示几百像素高，
  /// 按原图尺寸解码一张 3000px 的图会白白吃掉几 MB 内存。
  /// 硬编一个上限是「廉价且有效」的优化：3000×2121×4B ≈ 25MB → 900px 高约 2MB。
  static const int globalCacheHeight = 900;

  const BookCover({
    super.key,
    required this.relativePath,
    this.radius = BorderRadius.zero,
    this.enableBorder = true,
    this.cacheHeight = globalCacheHeight,
  });

  /// 只有这几种扩展名才当图片处理。
  /// 为什么？因为 coverPath 可能指向一个 .svg 或损坏文件 —— 交给
  /// Image.file 会抛异常，不如提前判断。
  bool _isWellKnownImageFile(String path) {
    final lower = path.toLowerCase();
    return lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.png') ||
        lower.endsWith('.webp');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // ★ 一句话拿到「这个路径对应的文件（或 null）」，且带缓存
    final coverFileAsync = ref.watch(coverFileProvider(relativePath));

    if (!_isWellKnownImageFile(relativePath ?? '')) {
      return _buildPlaceholder(context);
    }

    return coverFileAsync.when(
      loading: () => _buildPlaceholder(context, showIcon: false),
      error: (error, stack) => _buildPlaceholder(context, showIcon: false),
      data: (file) {
        if (file == null) {
          return _buildPlaceholder(context);
        }

        return Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            borderRadius: radius,
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
          ),
          foregroundDecoration: BoxDecoration(
            borderRadius: radius,
            border: enableBorder
                ? Border.all(color: Theme.of(context).dividerColor, width: 1)
                : null,
          ),
          child: Image.file(
            file,
            fit: BoxFit.cover,
            cacheHeight: cacheHeight,
            // ★ 不要小看这个参数：没有它，Hero 动画和列表滚动时
            //   会先闪一下白，然后才出图。
            gaplessPlayback: true,
            frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
              if (wasSynchronouslyLoaded) return child;
              // 图片解码完成前淡入，避免「啪」地跳出来
              return AnimatedOpacity(
                opacity: frame == null ? 0.0 : 1.0,
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOut,
                child: child,
              );
            },
            errorBuilder: (context, error, stackTrace) =>
                _buildPlaceholder(context, showIcon: false),
          ),
        );
      },
    );
  }

  /// 占位图：固定 210:297 的书籍封面比例
  Widget _buildPlaceholder(BuildContext context, {bool showIcon = true}) {
    return AspectRatio(
      aspectRatio: 210 / 297,
      child: Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          borderRadius: radius,
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
        ),
        foregroundDecoration: BoxDecoration(
          borderRadius: radius,
          border: enableBorder
              ? Border.all(color: Theme.of(context).dividerColor, width: 1)
              : null,
        ),
        child: showIcon
            ? Icon(
                Icons.menu_book_outlined,
                size: 40,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              )
            : null,
      ),
    );
  }
}
