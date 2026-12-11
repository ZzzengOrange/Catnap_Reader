import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/errors/user_facing_error.dart';
import '../../../core/webview/webview_engine_warmup.dart';
import '../application/bookshelf_notifier.dart';
import '../application/import_notifier.dart';
import '../data/book_repository.dart';
import '../data/folder_import_service.dart';
import 'widgets/book_grid_item.dart';

/// 书架页（Riverpod 版）。
class LibraryScreen extends ConsumerStatefulWidget {
  const LibraryScreen({super.key});

  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends ConsumerState<LibraryScreen> {
  @override
  void initState() {
    super.initState();
    // 书架首帧之后再预热 WebView 引擎：不跟 Rust/Isar 初始化抢启动资源。
    WidgetsBinding.instance.addPostFrameCallback((_) => preWarmWebViewEngine());
  }

  @override
  Widget build(BuildContext context) {
    // 一句话拿到整个书架的状态（含 loading / error）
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
        // AsyncValue.when：把三种状态一次性处理掉
        body: shelfAsync.when(
          loading: () =>
              const Center(child: CircularProgressIndicator(strokeWidth: 2)),
          error: (error, stackTrace) => Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(Icons.error_outline, size: 40),
                  const SizedBox(height: 12),
                  Text(
                    '书架加载失败：${userMessageFor(error)}',
                    textAlign: TextAlign.center,
                  ),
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
        floatingActionButton: isSelectionMode
            ? null
            : _buildFab(shelfAsync.valueOrNull),
      ),
    );
  }

  // AppBar（普通 / 多选两种形态）

  PreferredSizeWidget _buildAppBar(AsyncValue<BookshelfState> shelfAsync) {
    final state = shelfAsync.valueOrNull;

    // ── 多选模式 ──
    if (state?.isSelectionMode ?? false) {
      return AppBar(
        leading: IconButton(
          icon: const Icon(Icons.close),
          onPressed: () => ref
              .read(bookshelfNotifierProvider.notifier)
              .toggleSelectionMode(),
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
          tooltip: state?.viewMode == ViewMode.compact ? '切换为宽松布局' : '切换为紧凑布局',
          icon: Icon(
            state?.viewMode == ViewMode.compact
                ? Icons.view_agenda_outlined
                : Icons.grid_view_rounded,
          ),
          onPressed: state == null
              ? null
              : () {
                  final next = state.viewMode == ViewMode.relaxed
                      ? ViewMode.compact
                      : ViewMode.relaxed;
                  ref
                      .read(bookshelfNotifierProvider.notifier)
                      .changeViewMode(next);
                },
        ),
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

  // 网格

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

    final relaxed = state.viewMode == ViewMode.relaxed;
    final spacing = relaxed ? 16.0 : 8.0;

    return LayoutBuilder(
      builder: (context, constraints) {
        // 按可用宽度决定列数：手机 2–4 列，平板最多 8 列。
        // 不写死 maxCrossAxisExtent，避免窄屏只剩 1 列、宽屏留大片空白。
        final available = constraints.maxWidth - 32;
        // 目标卡片宽度：宽松 ≈112dp（手机 3 列），紧凑 ≈84dp（手机 4 列）。
        final target = relaxed ? 112.0 : 84.0;
        final maxColumns = relaxed ? 6 : 8;
        final columns = math.max(
          2,
          math.min(maxColumns, (available / target).round()),
        );
        final tileWidth = (available - spacing * (columns - 1)) / columns;

        // 文本放大时给标题区留出额外高度，避免无障碍字号下溢出。
        final scale = MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 1.6);
        final tileHeight = relaxed
            ? tileWidth * 4 / 3 + 92 * scale
            : tileWidth * 1.45;

        return GridView.builder(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            crossAxisSpacing: spacing,
            mainAxisSpacing: spacing,
            mainAxisExtent: tileHeight,
          ),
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
      },
    );
  }

  // 右下角按钮

  Widget _buildFab(BookshelfState? state) {
    return FloatingActionButton(
      tooltip: '导入 EPUB',
      onPressed: _showImportSheet,
      child: const Icon(Icons.add),
    );
  }

  // 交互

  /// 导入入口：文件 or 文件夹。
  Future<void> _showImportSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.insert_drive_file_outlined),
              title: const Text('导入 EPUB 文件'),
              onTap: () {
                Navigator.pop(sheetContext);
                _importEpub();
              },
            ),
            ListTile(
              leading: const Icon(Icons.folder_open_outlined),
              title: const Text('导入文件夹'),
              subtitle: const Text('递归读取子目录，自动跳过隐藏文件与非 EPUB'),
              onTap: () {
                Navigator.pop(sheetContext);
                _importFolder();
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Future<void> _importEpub() async {
    await ref.read(importNotifierProvider.notifier).pickAndImport();
  }

  /// 选目录 → 扫描（原生）→ 批量导入（带进度）→ 汇总。
  Future<void> _importFolder() async {
    final result = await FolderImportService.pickFolder();
    if (!mounted || result.cancelled) return;

    if (result.error != null) {
      await _showInfoDialog('无法读取文件夹', result.error!);
      return;
    }
    if (result.isEmpty) {
      await _showInfoDialog(
        '没有找到 EPUB 文件',
        '所选文件夹（含子目录）里没有可导入的 EPUB。\n'
            '跳过：隐藏 ${result.hidden} 个、非 EPUB ${result.unsupported} 个、'
            '无法读取 ${result.unreadable} 个。',
      );
      return;
    }

    final progress = ValueNotifier<(int, int, String)>(
      (0, result.files.length, '准备中'),
    );
    final navigator = Navigator.of(context);
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _FolderProgressDialog(progress: progress),
      ),
    );

    FolderImportSummary summary;
    try {
      summary = await ref
          .read(importNotifierProvider.notifier)
          .importFiles(
            result.files,
            onProgress: (done, total, name) {
              progress.value = (done, total, name);
            },
          );
    } finally {
      progress.dispose();
      if (mounted) navigator.pop();
      // 缓存副本已经复制进书库，删掉省空间；下次选择时原生也会再清一次。
      for (final file in result.files) {
        try {
          await File(file.path).delete();
        } catch (_) {
          // 删不掉不影响导入结果
        }
      }
    }

    if (!mounted) return;
    await _showInfoDialog(
      '导入完成',
      '成功 ${summary.imported} 本，重复 ${summary.duplicates} 本，失败 ${summary.failed} 本。\n'
          '跳过：隐藏 ${result.hidden} 个、非 EPUB ${result.unsupported} 个、'
          '无法读取 ${result.unreadable} 个。',
    );
  }

  Future<void> _showInfoDialog(String title, String message) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  void _showSortSheet(BookshelfState state) {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      // 7 个排序项 + 密度选项在 320dp 下会超出屏幕，必须可滚动并限制高度。
      isScrollControlled: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.85,
      ),
      builder: (sheetContext) {
        return SafeArea(
          child: SingleChildScrollView(
            child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  '排序方式',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              // ── 排序 ── Flutter 3.32+ 用 RadioGroup 统一管理选中值；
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
                child: Text(
                  '显示密度',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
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
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    RadioListTile<ViewMode>(
                      value: ViewMode.relaxed,
                      title: const Text('宽松（封面 + 书名 + 作者 + 进度）'),
                    ),
                    RadioListTile<ViewMode>(
                      value: ViewMode.compact,
                      title: const Text('紧凑（只有封面）'),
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
        ref
            .read(bookshelfNotifierProvider)
            .valueOrNull
            ?.selectedBookIds
            .length ??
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


/// 文件夹导入进度：确定性进度条 + 当前文件名。
class _FolderProgressDialog extends StatelessWidget {
  const _FolderProgressDialog({required this.progress});

  final ValueNotifier<(int, int, String)> progress;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('正在导入'),
      content: ValueListenableBuilder<(int, int, String)>(
        valueListenable: progress,
        builder: (context, value, _) {
          final (done, total, name) = value;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              LinearProgressIndicator(value: total == 0 ? null : done / total),
              const SizedBox(height: 12),
              Text('$done / $total'),
              const SizedBox(height: 4),
              Text(
                name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          );
        },
      ),
    );
  }
}
