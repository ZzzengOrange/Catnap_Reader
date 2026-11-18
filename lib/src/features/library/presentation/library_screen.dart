import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../application/bookshelf_notifier.dart';
import '../data/book_repository.dart';
import 'widgets/book_grid_item.dart';

/// 书架页（Riverpod 版）。
///
/// ★ 它是 ConsumerStatefulWidget 而不是 ConsumerWidget，
///   因为要处理「长按进入多选」这种需要本地 UI 交互状态的场景。
class LibraryScreen extends ConsumerStatefulWidget {
  const LibraryScreen({super.key});

  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends ConsumerState<LibraryScreen> {
  @override
  Widget build(BuildContext context) {
    // ★ 一句话拿到整个书架的状态（含 loading / error）
    final shelfAsync = ref.watch(bookshelfNotifierProvider);

    // 多选模式需要控制返回键：多选时按返回 = 退出多选，而不是退出 App
    final isSelectionMode = shelfAsync.valueOrNull?.isSelectionMode ?? false;

    return PopScope(
      canPop: !isSelectionMode,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        // 用户在多选模式按返回 → 退出多选
        ref.read(bookshelfNotifierProvider.notifier).toggleSelectionMode();
      },
      child: Scaffold(
        appBar: _buildAppBar(shelfAsync),
        // ★ AsyncValue.when：把三种状态一次性处理掉
        body: shelfAsync.when(
          loading: () => const Center(
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          error: (error, stackTrace) => Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(Icons.error_outline, size: 40),
                  const SizedBox(height: 12),
                  Text('书架加载失败：$error', textAlign: TextAlign.center),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: () => ref.invalidate(bookshelfNotifierProvider),
                    child: const Text('重试'),
                  ),
                ],
              ),
            ),
          ),
          data: (state) => _buildGrid(state),
        ),
        floatingActionButton: isSelectionMode ? null : _buildFab(),
      ),
    );
  }

  // ==================== AppBar（普通 / 多选两种形态）====================

  PreferredSizeWidget _buildAppBar(AsyncValue<BookshelfState> shelfAsync) {
    final state = shelfAsync.valueOrNull;

    // ── 多选模式 ──
    if (state?.isSelectionMode ?? false) {
      return AppBar(
        leading: IconButton(
          icon: const Icon(Icons.close),
          onPressed: () =>
              ref.read(bookshelfNotifierProvider.notifier).toggleSelectionMode(),
        ),
        title: Text('已选 ${state!.selectedBookIds.length} 本'),
        actions: [
          IconButton(
            tooltip: '全选',
            icon: const Icon(Icons.select_all),
            onPressed: () =>
                ref.read(bookshelfNotifierProvider.notifier).selectAll(),
          ),
          IconButton(
            tooltip: '删除',
            icon: const Icon(Icons.delete_outline),
            onPressed: state.hasSelection ? _confirmDeleteSelected : null,
          ),
        ],
      );
    }

    // ── 普通模式 ──
    return AppBar(
      title: const Text('书架'),
      actions: [
        IconButton(
          tooltip: '排序',
          icon: const Icon(Icons.sort),
          onPressed: state == null ? null : () => _showSortSheet(state),
        ),
        IconButton(
          tooltip: '设置',
          icon: const Icon(Icons.settings_outlined),
          onPressed: () => context.pushNamed('settings'),
        ),
      ],
    );
  }

  // ==================== 网格 ====================

  Widget _buildGrid(BookshelfState state) {
    if (state.books.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.menu_book_outlined,
              size: 56,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 16),
            Text(
              '书架是空的',
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            const Text('点右下角「+」加一本'),
          ],
        ),
      );
    }

    // ★ 两种密度的网格参数
    final gridDelegate = switch (state.viewMode) {
      ViewMode.relaxed => const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 180,
          childAspectRatio: 0.55,
          crossAxisSpacing: 16,
          mainAxisSpacing: 16,
        ),
      ViewMode.compact => const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 120,
          childAspectRatio: 0.68,
          crossAxisSpacing: 8,
          mainAxisSpacing: 8,
        ),
    };

    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
      gridDelegate: gridDelegate,
      itemCount: state.books.length,
      itemBuilder: (context, index) {
        final book = state.books[index];
        return BookGridItem(
          book: book,
          isSelectionMode: state.isSelectionMode,
          isSelected: state.selectedBookIds.contains(book.id),
          viewMode: state.viewMode,
          onLongPress: () {
            if (!state.isSelectionMode) {
              // 触觉反馈：长按成功的「手感」很重要
              HapticFeedback.selectionClick();
              final notifier = ref.read(bookshelfNotifierProvider.notifier);
              notifier.toggleSelectionMode();
              notifier.toggleItemSelection(book);
            }
          },
        );
      },
    );
  }

  // ==================== 右下角按钮 ====================

  Widget _buildFab() {
    return FloatingActionButton(
      tooltip: '添加测试书籍',
      onPressed: _addManualBook,
      child: const Icon(Icons.add),
    );
  }

  // ==================== 交互 ====================

  Future<void> _addManualBook() async {
    // ⚠️ 第 4 章先用「手工数据」验证界面。
    //    第 5 章这里会换成「选一个 EPUB 文件并导入」。
    final notifier = ref.read(bookshelfNotifierProvider.notifier);
    final index =
        (ref.read(bookshelfNotifierProvider).valueOrNull?.books.length ?? 0) + 1;
    await notifier.addBook(
      title: '手工测试书 #$index',
      author: '第 4 章',
    );
  }

  void _showSortSheet(BookshelfState state) {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        return SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: Text('排序方式',
                      style: TextStyle(fontWeight: FontWeight.w600)),
                ),
                // ── 排序 ──
                //
                // ⚠️ Flutter 3.32 起，RadioListTile 的 groupValue / onChanged
                //    被废弃，改由外层的 RadioGroup 统一管理选中值与回调。
                //    所以这里用 RadioGroup 包住一组 RadioListTile（不再传 groupValue）。
                RadioGroup<BookSortBy>(
                  groupValue: state.sortBy,
                  onChanged: (value) {
                    if (value == null) return;
                    ref
                        .read(bookshelfNotifierProvider.notifier)
                        .changeSortOrder(value);
                    Navigator.pop(sheetContext);
                  },
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final entry in const {
                        BookSortBy.recentlyAdded: '最近导入',
                        BookSortBy.recentlyRead: '最近阅读',
                        BookSortBy.progress: '阅读进度',
                        BookSortBy.titleAsc: '书名 A→Z',
                        BookSortBy.titleDesc: '书名 Z→A',
                        BookSortBy.authorAsc: '作者 A→Z',
                        BookSortBy.authorDesc: '作者 Z→A',
                      }.entries)
                        RadioListTile<BookSortBy>(
                          value: entry.key,
                          title: Text(entry.value),
                        ),
                    ],
                  ),
                ),
                const Divider(),
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: Text('显示密度',
                      style: TextStyle(fontWeight: FontWeight.w600)),
                ),
                // ── 密度 ──
                RadioGroup<ViewMode>(
                  groupValue: state.viewMode,
                  onChanged: (value) {
                    if (value == null) return;
                    ref
                        .read(bookshelfNotifierProvider.notifier)
                        .changeViewMode(value);
                    Navigator.pop(sheetContext);
                  },
                  child: const Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      RadioListTile<ViewMode>(
                        value: ViewMode.relaxed,
                        title: Text('宽松（封面 + 书名 + 作者 + 进度）'),
                      ),
                      RadioListTile<ViewMode>(
                        value: ViewMode.compact,
                        title: Text('紧凑（只有封面）'),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _confirmDeleteSelected() async {
    final count =
        ref.read(bookshelfNotifierProvider).valueOrNull?.selectedBookIds.length ??
            0;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除书籍'),
        content: Text('确定要删除选中的 $count 本书吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await ref.read(bookshelfNotifierProvider.notifier).deleteSelected();
    }
  }
}
