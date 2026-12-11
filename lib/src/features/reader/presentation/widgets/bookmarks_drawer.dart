import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/bookmark_notifier.dart';
import '../../domain/bookmark.dart';

/// 书签列表抽屉。
class BookmarksDrawer extends ConsumerWidget {
  final String fileHash;

  /// 点击某条书签时回调（由阅读页负责跳转）
  final void Function(Bookmark bookmark) onJumpTo;

  const BookmarksDrawer({
    super.key,
    required this.fileHash,
    required this.onJumpTo,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(bookmarkListProvider(fileHash));
    final theme = Theme.of(context);
    final count = async.valueOrNull?.length;

    return Drawer(
      backgroundColor: theme.colorScheme.surface,
      child: SafeArea(
        child: Column(
          children: [
            ListTile(
              leading: const Icon(Icons.bookmarks_outlined),
              title: const Text('书签'),
              subtitle: Text(count == null ? '读取中…' : '$count 条'),
            ),
            const Divider(height: 1),
            Expanded(
              child: async.when(
                loading: () => const Center(
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                error: (error, stackTrace) => Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text('读取书签失败：$error', textAlign: TextAlign.center),
                  ),
                ),
                data: (list) {
                  if (list.isEmpty) return _buildEmpty(theme);

                  return ListView.separated(
                    itemCount: list.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final b = list[index];
                      return Dismissible(
                        // 必须用主键：用 index 会让"删了这条、消失的是另一条"
                        key: ValueKey(b.id),
                        direction: DismissDirection.endToStart,
                        background: Container(
                          alignment: Alignment.centerRight,
                          padding: const EdgeInsets.only(right: 20),
                          color: theme.colorScheme.errorContainer,
                          child: Icon(
                            Icons.delete_outline,
                            color: theme.colorScheme.onErrorContainer,
                          ),
                        ),
                        confirmDismiss: (_) => _confirmDelete(context),
                        onDismissed: (_) {
                          ref
                              .read(bookmarkListProvider(fileHash).notifier)
                              .removeBookmark(b.id);
                        },
                        child: ListTile(
                          leading: const Icon(Icons.bookmark_outline),
                          title: Text(
                            b.chapterTitle ?? '第 ${b.spineIndex + 1} 章',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                (b.excerpt?.isNotEmpty ?? false)
                                    ? b.excerpt!
                                    : '进度 ${(b.scrollRatio * 100).toStringAsFixed(0)}%',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                _formatTime(b.createdAt),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                          onTap: () {
                            // 先关抽屉再跳：跳转要等 WebView 滚动，抽屉还开着的话用户会看到"跳了但被挡住"。
                            Navigator.of(context).pop();
                            onJumpTo(b);
                          },
                        ),
                      );
                    },
                  );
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
          '还没有书签。\n读到喜欢的地方，点顶部工具栏的书签图标。',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  Future<bool> _confirmDelete(BuildContext context) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除这条书签？'),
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
    return result ?? false;
  }

  /// 把毫秒时间戳变成"刚刚 / 3 分钟前 / 2 天前 / 2026-03-13"
  static String _formatTime(int ms) {
    final t = DateTime.fromMillisecondsSinceEpoch(ms);
    final diff = DateTime.now().difference(t);

    if (diff.inMinutes < 1) return '刚刚';
    if (diff.inHours < 1) return '${diff.inMinutes} 分钟前';
    if (diff.inDays < 1) return '${diff.inHours} 小时前';
    if (diff.inDays < 7) return '${diff.inDays} 天前';

    final y = t.year.toString().padLeft(4, '0');
    final m = t.month.toString().padLeft(2, '0');
    final d = t.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }
}
