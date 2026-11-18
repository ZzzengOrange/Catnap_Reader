import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/widgets/book_cover.dart';
import '../../application/bookshelf_notifier.dart';
import '../../domain/book.dart';

/// 书架网格里的单个书籍卡片。
///
/// ★ 它是一个 ConsumerWidget —— 因为它需要在 onTap 里
///   `ref.read(...)` 调 notifier 的方法。
///   注意：它**不 watch 任何 provider**，所以书架状态变化时
///   它只在父级传入的参数变化时才重建。这是「精准重建」的关键。
class BookGridItem extends ConsumerWidget {
  final Book book;
  final bool isSelectionMode;
  final bool isSelected;
  final ViewMode viewMode;
  final VoidCallback? onLongPress;

  const BookGridItem({
    super.key,
    required this.book,
    required this.isSelectionMode,
    required this.isSelected,
    required this.viewMode,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return GestureDetector(
      onTap: () => _handleTap(context, ref),
      onLongPress: onLongPress,
      child: Stack(
        children: [
          // ── 主体：按密度分两种布局 ──
          switch (viewMode) {
            ViewMode.relaxed => _buildRelaxed(context),
            ViewMode.compact => Positioned.fill(child: _buildCompact(context)),
          },

          // ── 多选时的勾选圆点（左上角）──
          if (isSelectionMode)
            Positioned(top: 8, left: 8, child: _buildCheckbox(context)),
        ],
      ),
    );
  }

  // ==================== 宽松模式：封面 + 书名 + 作者 + 进度条 ====================

  Widget _buildRelaxed(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              // 选中时盖一层半透明色
              if (isSelectionMode)
                Positioned.fill(
                  child: Container(
                    decoration: BoxDecoration(
                      color: isSelected
                          ? Theme.of(context).colorScheme.primary.withAlpha(102)
                          : Theme.of(context)
                              .colorScheme
                              .onSurface
                              .withAlpha(51),
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
                ),
              BookCover(
                relativePath: book.coverPath,
                radius: BorderRadius.circular(6),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // 书名（最多两行）
        Text(
          book.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w500, fontSize: 14),
        ),
        const SizedBox(height: 4),

        // 作者
        if (book.author.isNotEmpty)
          Text(
            book.author,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              fontSize: 12,
            ),
          ),

        // 进度条（只有读过才显示）
        if (book.readingProgress > 0 && !book.isDeleted)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(
                value: book.readingProgress,
                minHeight: 3,
              ),
            ),
          ),
      ],
    );
  }

  // ==================== 紧凑模式：只有封面 + 书名渐变叠层 ====================

  Widget _buildCompact(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        BookCover(
          relativePath: book.coverPath,
          radius: BorderRadius.circular(6),
        ),

        // 底部渐变 + 书名
        Positioned(
          bottom: 0,
          left: 0,
          right: 0,
          child: ClipRRect(
            borderRadius:
                const BorderRadius.vertical(bottom: Radius.circular(6)),
            child: Container(
              padding: const EdgeInsets.fromLTRB(6, 32, 6, 6),
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.transparent, Colors.black87],
                ),
              ),
              child: Text(
                book.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
        ),

        // 右上角进度徽章
        if (book.readingProgress > 0 &&
            !book.isFinished &&
            !isSelectionMode)
          Positioned(
            top: 8,
            right: 8,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                color:
                    Theme.of(context).colorScheme.shadow.withValues(alpha: 0.8),
                child: Text(
                  '${(book.readingProgress * 100).toStringAsFixed(0)}%',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ),

        // 选中遮罩
        if (isSelectionMode)
          Positioned.fill(
            child: Container(
              decoration: BoxDecoration(
                color: isSelected
                    ? Theme.of(context).colorScheme.primary.withAlpha(102)
                    : Theme.of(context).colorScheme.onSurface.withAlpha(51),
                borderRadius: BorderRadius.circular(6),
              ),
            ),
          ),
      ],
    );
  }

  // ==================== 勾选圆点 ====================

  Widget _buildCheckbox(BuildContext context) {
    return Container(
      width: 24,
      height: 24,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: isSelected
            ? Theme.of(context).colorScheme.primary
            : Theme.of(context).colorScheme.surface,
        border: Border.all(
          color: isSelected
              ? Theme.of(context).colorScheme.primaryContainer
              : Theme.of(context).colorScheme.outline,
          width: 2,
        ),
      ),
      child: isSelected
          ? Icon(
              Icons.check_outlined,
              size: 16,
              color: Theme.of(context).colorScheme.onPrimary,
            )
          : null,
    );
  }

  // ==================== 点击：本章的关键交互 ====================

  void _handleTap(BuildContext context, WidgetRef ref) {
    if (isSelectionMode) {
      // 多选模式下点一下 = 切换选中，不跳转
      ref.read(bookshelfNotifierProvider.notifier).toggleItemSelection(book);
    } else {
      // ★ 三行关键代码：
      //   ① ref.read（不是 watch）——只取「动作发起者」，不订阅重建
      //   ② extra: book —— 详情页可以秒出画面，同时后台按 hash 查最新
      //   ③ then(...) —— 从详情页回来静默刷新（可能改了书名）
      final notifier = ref.read(bookshelfNotifierProvider.notifier);
      context.push('/book/${book.fileHash}', extra: book).then((_) {
        notifier.reloadQuietly();
      });
    }
  }
}
