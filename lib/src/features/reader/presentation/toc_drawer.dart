// 目录抽屉：可展开的多级目录 + 当前章节高亮 + 自动滚动到当前项。

import 'package:flutter/material.dart';

import '../../../core/widgets/book_cover.dart';
import '../../library/domain/book.dart';
import '../../library/domain/epub_toc.dart';

/// 列表里的一「行」：目录项 + 显示时需要的附加状态。
class _TocRow {
  final TocItem item;
  final int depth;
  final bool isExpanded;
  final bool hasChildren;

  const _TocRow({
    required this.item,
    required this.depth,
    required this.isExpanded,
    required this.hasChildren,
  });
}

class TocDrawer extends StatefulWidget {
  final Book book;
  final List<TocItem> toc;

  /// 当前该高亮的目录项（可能有多个，比如章 + 小节同时可见）。
  final Set<TocItem> activeItems;

  /// 用户点了某个可跳转条目。
  final void Function(TocItem item) onItemSelected;

  /// 用户点了顶部书籍信息区（通常跳回全书第一页）。
  final VoidCallback onCoverTap;

  /// 这本书的书签数量（显示在"书签"入口上）。
  final int bookmarkCount;

  /// 用户点了"书签"入口（阅读页负责先关目录、再开右侧书签抽屉）。
  final VoidCallback onOpenBookmarks;

  /// 单行高度。
  static const double rowHeight = 56.0;

  const TocDrawer({
    super.key,
    required this.book,
    required this.toc,
    required this.activeItems,
    required this.onItemSelected,
    required this.onCoverTap,
    required this.bookmarkCount,
    required this.onOpenBookmarks,
  });

  @override
  State<TocDrawer> createState() => TocDrawerState();
}

/// 公开 State 是为了让阅读器在 `onDrawerChanged` 里调用 [scrollToActive]。
class TocDrawerState extends State<TocDrawer> {
  final ScrollController _scrollController = ScrollController();

  /// 已展开的节点。
  final Set<TocItem> _expanded = {};

  /// 缓存「按当前展开状态摊平后的可见行」，避免 build 里重复递归。
  List<_TocRow> _rows = [];

  bool _didAutoScroll = false;

  @override
  void initState() {
    super.initState();
    _autoExpandParentsOfActive();
    _rebuildRows(notify: false);
    // 首帧之后再滚动，此时 ListView 才 attach 到 ScrollController，否则 jumpTo 会抛 "ScrollController not attached to any scroll views"。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scrollToFirstActive();
    });
  }

  @override
  void didUpdateWidget(covariant TocDrawer oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (!identical(widget.toc, oldWidget.toc)) {
      // 换书了：清状态重来
      _expanded.clear();
      _didAutoScroll = false;
      _autoExpandParentsOfActive();
      _rebuildRows();
      return;
    }

    // 只是高亮变了：可能需要自动展开新条目的父级
    if (!_setEquals(widget.activeItems, oldWidget.activeItems)) {
      if (_autoExpandParentsOfActive()) {
        _rebuildRows();
      }
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  static bool _setEquals(Set<TocItem> a, Set<TocItem> b) {
    if (a.length != b.length) return false;
    for (final item in a) {
      if (!b.contains(item)) return false;
    }
    return true;
  }

  /// 把所有「当前高亮条目的祖先」标记为展开。
  bool _autoExpandParentsOfActive() {
    if (widget.activeItems.isEmpty) return false;
    var changed = false;

    // 递归找到 target，回溯时把路上的父节点全部展开。
    bool visit(TocItem node, TocItem target) {
      if (identical(node, target)) return true;
      for (final child in node.children) {
        if (visit(child, target)) {
          if (_expanded.add(node)) changed = true;
          return true;
        }
      }
      return false;
    }

    for (final root in widget.toc) {
      for (final active in widget.activeItems) {
        visit(root, active);
      }
    }
    return changed;
  }

  /// 按展开状态把树摊平成可见行列表。
  void _rebuildRows({bool notify = true}) {
    final rows = <_TocRow>[];

    void traverse(List<TocItem> items, int depth) {
      for (final item in items) {
        final isExpanded = _expanded.contains(item);
        final hasChildren = item.hasChildren;
        rows.add(
          _TocRow(
            item: item,
            depth: depth,
            isExpanded: isExpanded,
            hasChildren: hasChildren,
          ),
        );
        // 关键：只有展开时才把子节点放进列表
        if (hasChildren && isExpanded) {
          traverse(item.children, depth + 1);
        }
      }
    }

    traverse(widget.toc, 0);

    if (notify) {
      setState(() => _rows = rows);
    } else {
      _rows = rows;
    }
  }

  void _toggle(TocItem item) {
    if (!_expanded.remove(item)) {
      _expanded.add(item);
    }
    _rebuildRows();
  }

  /// 抽屉每次打开时由外部调用：重新滚到当前高亮项。
  void scrollToActive() {
    _didAutoScroll = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scrollToFirstActive();
    });
  }

  /// 打开抽屉时，把当前高亮行滚到视口里（只做一次）。
  void _scrollToFirstActive() {
    if (_didAutoScroll) return;
    if (widget.activeItems.isEmpty || _rows.isEmpty) return;
    if (!_scrollController.hasClients) return;

    final index = _rows.indexWhere(
      (row) => widget.activeItems.contains(row.item),
    );
    if (index == -1) return;

    // 目标：让这一行大致落在视口中的上部 1/4 处。
    final viewport = _scrollController.position.viewportDimension;
    final target = (index * TocDrawer.rowHeight) - viewport / 4;
    _scrollController.jumpTo(
      target.clamp(0.0, _scrollController.position.maxScrollExtent),
    );
    _didAutoScroll = true;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Drawer(
      backgroundColor: theme.colorScheme.surface,
      child: SafeArea(
        child: Column(
          children: [
            _buildHeader(theme),
            const Divider(height: 1),
            // 书签入口。
            ListTile(
              leading: const Icon(Icons.bookmarks_outlined),
              title: const Text('书签'),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${widget.bookmarkCount}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    Icons.chevron_right,
                    size: 18,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ],
              ),
              onTap: () {
                Navigator.of(context).pop();
                widget.onOpenBookmarks();
              },
            ),
            const Divider(height: 1),
            Expanded(
              child: widget.toc.isEmpty
                  ? _buildEmpty(theme)
                  : ListView.builder(
                      controller: _scrollController,
                      // 固定行高：ListView 不用测量每一项就能算出总高度。
                      itemExtent: TocDrawer.rowHeight,
                      itemCount: _rows.length + 1, // 末尾留一行空白，视觉不贴底
                      itemBuilder: (context, index) {
                        if (index == _rows.length) {
                          return const SizedBox(height: TocDrawer.rowHeight);
                        }
                        return _buildRow(context, theme, _rows[index]);
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmpty(ThemeData theme) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          '这本书没有目录信息',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  Widget _buildRow(BuildContext context, ThemeData theme, _TocRow row) {
    final item = row.item;
    final isActive = widget.activeItems.contains(item);
    // 每层缩进 16px；
    final paddingLeft = 16.0 + row.depth * 16.0;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () {
          if (row.hasChildren) {
            // 有子节点 → 这一下只展开/收起，不跳转。
            _toggle(item);
          } else if (item.isNavigable) {
            widget.onItemSelected(item);
            Navigator.of(context).pop(); // 关抽屉
          }
          // 既没子节点也没有 href 的纯分组节点：什么都不做
        },
        child: Container(
          padding: EdgeInsets.only(left: paddingLeft, right: 16),
          alignment: Alignment.centerLeft,
          child: Row(
            children: [
              // 展开箭头：占用固定宽度，让文字左边缘对齐
              SizedBox(
                width: 28,
                child: row.hasChildren
                    ? Icon(
                        row.isExpanded
                            ? Icons.expand_more_outlined
                            : Icons.chevron_right_outlined,
                        size: 20,
                        color: theme.colorScheme.onSurfaceVariant,
                      )
                    : null,
              ),
              Expanded(
                child: Text(
                  item.label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: isActive ? FontWeight.w600 : FontWeight.w400,
                    color: isActive
                        ? theme.colorScheme.onSurface
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              // 高亮指示：右侧一个小圆点
              if (isActive)
                Icon(Icons.circle, size: 6, color: theme.colorScheme.primary),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(ThemeData theme) {
    return InkWell(
      onTap: () {
        widget.onCoverTap();
        Navigator.of(context).pop();
      },
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 56,
              height: 84,
              child: BookCover(
                relativePath: widget.book.coverPath,
                radius: BorderRadius.circular(4),
                enableBorder: false,
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.book.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium,
                  ),
                  if (widget.book.author.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      widget.book.author,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  Text(
                    '共 ${widget.toc.expand((e) => e.flatten()).length} 章',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
