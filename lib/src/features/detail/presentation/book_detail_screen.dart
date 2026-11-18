import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/database/providers.dart';
import '../../../core/services/toast_service.dart';
import '../../library/application/bookshelf_notifier.dart';
import '../../library/domain/book.dart';

/// 书籍详情页。
///
/// 它接收两种数据：
/// - [bookId]：来自**路径参数** `/book/:id`，一定有值（没有就匹配不上这条路由）
/// - [initialBook]：来自**extra**，可能为 null（别的入口进来时不会带）
///
/// 这个「一个必填 + 一个可选」的组合是真实项目里最常见的形态：
/// 从书架点进来时有完整对象，可以直接渲染；
/// 从「分享打开文件」进来时只有 id，需要自己去数据库查。
class BookDetailScreen extends ConsumerWidget {
  final String bookId;
  final Book? initialBook;

  const BookDetailScreen({
    super.key,
    required this.bookId,
    this.initialBook,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final book = initialBook;

    return Scaffold(
      appBar: AppBar(
        title: Text('详情 $bookId'),
        actions: [
          // ★ 第 4 章的「技术核心」需要一个能改数据的入口：
          //   在这里改名 → 书架页（watch 同一个 provider）自动变新名字。
          if (book != null)
            IconButton(
              tooltip: '修改书名',
              icon: const Icon(Icons.edit_outlined),
              onPressed: () => _renameTitle(context, ref, book),
            ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('书籍详情页 /book/:id',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
            const SizedBox(height: 16),
            Text('bookId（来自路径参数）= $bookId'),
            const SizedBox(height: 8),
            Text(
              'initialBook（来自 extra）= '
              '${book == null ? '（没有 extra，需要按 id 去数据库查）' : '${book.title} · ${book.author}'}',
            ),
            const SizedBox(height: 32),
            Row(
              children: [
                FilledButton(
                  onPressed: () => context.pushNamed(
                    'reader',
                    pathParameters: {'id': bookId},
                  ),
                  child: const Text('开始阅读'),
                ),
                const SizedBox(width: 12),
                OutlinedButton(
                  // go 会「替换」当前栈顶；pop 会回到上一页。
                  // 这里用 pop 更符合用户预期：从详情返回书架。
                  onPressed: () => context.pop(),
                  child: const Text('返回'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// 改书名：写数据库 → 让书架 provider 失效重算。
  ///
  /// ★ 为什么是 `ref.invalidate` 而不是让书架页在 `.then(...)` 里刷新？
  ///   因为 `.then(...)` 是「打补丁」：只要有一个入口忘了写就出 bug。
  ///   invalidate 是「声明式」的：数据源变了，所有 watch 它的页面都重算 ——
  ///   不管用户是从哪个入口、以什么顺序回到书架。
  Future<void> _renameTitle(
    BuildContext context,
    WidgetRef ref,
    Book book,
  ) async {
    final controller = TextEditingController(text: book.title);
    final newTitle = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('修改书名'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: '书名'),
          onSubmitted: (value) => Navigator.pop(dialogContext, value.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(dialogContext, controller.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    controller.dispose();

    if (newTitle == null || newTitle.isEmpty || newTitle == book.title) {
      return;
    }

    await ref.read(bookRepositoryProvider).updateMetadata(
          bookId: book.id,
          title: newTitle,
        );

    // 数据库变了 → 书架重算。这一行就是「改了立刻生效」的关键。
    ref.invalidate(bookshelfNotifierProvider);

    ToastService.showSuccess('书名已更新：$newTitle');
  }
}
