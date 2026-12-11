import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:go_router/go_router.dart';

import '../../../core/database/providers.dart';
import '../../../core/services/share_service.dart';
import '../../../core/errors/user_facing_error.dart';
import '../../../core/providers/cover_file_provider.dart';
import '../../../core/services/toast_service.dart';
import '../../../core/storage/app_storage.dart';
import '../../../core/widgets/book_cover.dart';
import '../../library/application/bookshelf_notifier.dart';
import '../../library/data/services/cover_service.dart';
import '../../library/domain/book.dart';

/// 书籍详情页。
class BookDetailScreen extends ConsumerStatefulWidget {
  final String bookId;
  final Book? initialBook;

  const BookDetailScreen({super.key, required this.bookId, this.initialBook});

  @override
  ConsumerState<BookDetailScreen> createState() => _BookDetailScreenState();
}

class _BookDetailScreenState extends ConsumerState<BookDetailScreen> {
  Book? _book;
  bool _loading = false;
  String? _error;

  /// 改名 / 换封面后本页显示用的值（详情页不 watch 书架，拿的是快照）。
  String? _title;
  String? _coverPath;

  @override
  void initState() {
    super.initState();
    _book = widget.initialBook;
    _title = _book?.title;
    _coverPath = _book?.coverPath;
    if (_book == null) {
      _loading = true;
      _load();
    }
  }

  Future<void> _load() async {
    try {
      final book = await ref
          .read(bookRepositoryProvider)
          .getBookByHash(widget.bookId);
      if (!mounted) return;
      setState(() {
        _book = book;
        _title = book?.title;
        _coverPath = book?.coverPath;
        _loading = false;
        _error = book == null ? '这本书不在书架里（可能已被删除）' : null;
      });
    } catch (e) {
      debugPrint('[detail] 读取书籍失败：$e');
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = userMessageFor(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final book = _book;

    return Scaffold(
      appBar: AppBar(
        title: const Text('书籍详情'),
        actions: [
          if (book != null) ...[
            IconButton(
              tooltip: '分享书籍',
              icon: const Icon(Icons.ios_share_outlined),
              onPressed: _shareBook,
            ),
            IconButton(
              tooltip: '编辑书籍信息',
              icon: const Icon(Icons.edit_outlined),
              onPressed: _editMetadata,
            ),
            IconButton(
              tooltip: '更换封面',
              icon: const Icon(Icons.add_photo_alternate_outlined),
              onPressed: _changeCover,
            ),
          ],
        ],
      ),
      body: _buildBody(theme, book),
    );
  }

  Widget _buildBody(ThemeData theme, Book? book) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }

    if (_error != null || book == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.error_outline, size: 40),
              const SizedBox(height: 12),
              Text(_error ?? '找不到这本书', textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () {
                  setState(() {
                    _loading = true;
                    _error = null;
                  });
                  _load();
                },
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }

    final title = _title ?? book.title;
    final percent = (book.readingProgress.clamp(0.0, 1.0) * 100).round();
    final chapter = book.totalChapters > 0
        ? '第 ${book.currentChapterIndex + 1}/${book.totalChapters} 章'
        : '第 ${book.currentChapterIndex + 1} 章';

    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 24, 24, 40),
      children: [
        Center(
          child: SizedBox(
            width: 168,
            child: AspectRatio(
              aspectRatio: 210 / 297,
              child: BookCover(
                relativePath: _coverPath,
                radius: BorderRadius.circular(10),
              ),
            ),
          ),
        ),
        const SizedBox(height: 24),
        Text(
          title,
          textAlign: TextAlign.center,
          style: theme.textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        if (book.author.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            book.author,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
        if ((book.description ?? '').trim().isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            book.description!.trim(),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
        const SizedBox(height: 20),
        if (book.readingProgress > 0) ...[
          ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: LinearProgressIndicator(
              value: book.readingProgress.clamp(0.0, 1.0),
              minHeight: 4,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '已读 $percent% · $chapter',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ] else
          Text(
            '还没有开始读',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        const SizedBox(height: 28),
        FilledButton.icon(
          onPressed: () async {
            await context.pushNamed(
              'reader',
              pathParameters: {'id': widget.bookId},
            );
            // 阅读期间进度一直在写库，但本页拿到的是路由 extra 里的旧快照，
            // 不重读就会一直显示「打开详情那一刻」的章号/百分比。
            if (!mounted) return;
            await _load();
          },
          icon: const Icon(Icons.menu_book_outlined),
          label: Text(book.readingProgress > 0 ? '继续阅读' : '开始阅读'),
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: _changeCover,
          icon: const Icon(Icons.add_photo_alternate_outlined),
          label: const Text('更换封面'),
        ),
        const SizedBox(height: 28),
        Text(
          'fileHash：${widget.bookId}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
          ),
        ),
      ],
    );
  }

  // 改名

  Future<void> _shareBook() async {
    final book = _book;
    final relative = book?.filePath;
    if (book == null || relative == null || relative.isEmpty) {
      ToastService.showInfo('这本书没有本地文件');
      return;
    }
    try {
      // FileProvider 只暴露 files/ 与 cache/，而 Flutter 文档目录是 app_flutter/，
      // 直接分享会报 "Failed to find configured root"。先复制到缓存再分享。
      final source = File('${AppStorage.documentsPath}$relative');
      final tmpDir = await getTemporaryDirectory();
      final dest = File('${tmpDir.path}/share/${p.basename(source.path)}');
      await dest.parent.create(recursive: true);
      await source.copy(dest.path);
      await ShareService.shareFile(path: dest.path, title: book.title);
    } catch (e) {
      debugPrint('[share] 失败：$e');
      ToastService.showInfo('分享失败，请重试');
    }
  }

  /// 编辑元数据：书名必填，作者/简介可选；校验失败留在弹窗内提示。
  Future<void> _editMetadata() async {
    final book = _book;
    if (book == null) return;

    final draft = await showDialog<_MetadataDraft>(
      context: context,
      builder: (_) => _MetadataEditorDialog(
        title: _title ?? book.title,
        author: book.author,
        description: book.description ?? '',
      ),
    );
    if (draft == null) return;

    try {
      await ref
          .read(bookRepositoryProvider)
          .updateMetadata(
            bookId: book.id,
            title: draft.title,
            author: draft.author,
            description: draft.description,
          );
      if (!mounted) return;
      ref.invalidate(bookshelfNotifierProvider);
      setState(() {
        _title = draft.title;
        book.title = draft.title;
        book.author = draft.author;
        book.description = draft.description;
      });
      ToastService.showSuccess('书籍信息已更新');
    } catch (e) {
      debugPrint('[detail] 保存元数据失败：$e');
      if (!mounted) return;
      ToastService.showError('保存失败：${userMessageFor(e)}');
    }
  }

  // 换封面

  Future<void> _changeCover() async {
    final book = _book;
    if (book == null) return;

    final PlatformFile? picked;
    try {
      picked = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: const ['jpg', 'jpeg', 'png', 'webp'],
      );
    } catch (e) {
      debugPrint('[detail] 打开图片选择器失败：$e');
      ToastService.showError('打不开图片选择器：${userMessageFor(e)}');
      return;
    }
    if (picked == null) return; // 用户取消

    final path = picked.path;
    if (path == null) {
      ToastService.showError('拿不到图片路径，请换一张试试');
      return;
    }

    final oldCover = _coverPath;
    try {
      final service = CoverService(
        bookRepository: ref.read(bookRepositoryProvider),
      );
      final newCover = await service.replaceCover(
        book: book,
        source: File(path),
      );

      if (!mounted) return;

      // ① 让 provider 的"文件存在性"缓存作废
      ref.invalidate(coverFileProvider(oldCover));
      ref.invalidate(coverFileProvider(newCover));
      // ② 让 Flutter 的图片解码缓存作废 —— 只 invalidate provider 不够，FileImage 的缓存键是"路径 + scale"，同一个路径换了内容它不会重解码。
      await _evictCoverImage(oldCover);
      await _evictCoverImage(newCover);

      if (!mounted) return;
      setState(() {
        _coverPath = newCover;
        // 同步这份内存快照：下次再换封面时，service 才会删对"上一张"。
        book.coverPath = newCover;
      });
      // ③ 书架也换图
      ref.invalidate(bookshelfNotifierProvider);
      ToastService.showSuccess('封面已更新');
    } on CoverException catch (e) {
      ToastService.showError(e.message);
    } catch (e) {
      debugPrint('[detail] 更换封面失败：$e');
      ToastService.showError(userMessageFor(e));
    }
  }

  Future<void> _evictCoverImage(String? relativePath) async {
    if (relativePath == null || relativePath.isEmpty) return;
    try {
      final file = File('${AppStorage.documentsPath}$relativePath');
      if (await file.exists()) {
        await FileImage(file).evict();
      }
    } catch (e) {
      debugPrint('[detail] 清理封面缓存失败（忽略）：$e');
    }
  }
}


/// 元数据编辑结果（弹窗只负责收集，落库在页面层）。
class _MetadataDraft {
  const _MetadataDraft(this.title, this.author, this.description);

  final String title;
  final String author;
  final String description;
}

/// 元数据编辑弹窗：三个字段、就地校验、字数上限。
class _MetadataEditorDialog extends StatefulWidget {
  const _MetadataEditorDialog({
    required this.title,
    required this.author,
    required this.description,
  });

  final String title;
  final String author;
  final String description;

  @override
  State<_MetadataEditorDialog> createState() => _MetadataEditorDialogState();
}

class _MetadataEditorDialogState extends State<_MetadataEditorDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _title =
      TextEditingController(text: widget.title);
  late final TextEditingController _author =
      TextEditingController(text: widget.author);
  late final TextEditingController _description =
      TextEditingController(text: widget.description);

  @override
  void dispose() {
    _title.dispose();
    _author.dispose();
    _description.dispose();
    super.dispose();
  }

  void _submit() {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    Navigator.pop(
      context,
      _MetadataDraft(
        _title.text.trim(),
        _author.text.trim(),
        _description.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('编辑书籍信息'),
      content: SizedBox(
        width: 360,
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  controller: _title,
                  autofocus: true,
                  maxLength: 60,
                  textInputAction: TextInputAction.next,
                  decoration: const InputDecoration(
                    labelText: '书名',
                    helperText: '必填',
                  ),
                  validator: (value) {
                    final text = (value ?? '').trim();
                    if (text.isEmpty) return '书名不能为空';
                    if (text.length > 60) return '书名最多 60 字';
                    return null;
                  },
                ),
                const SizedBox(height: 4),
                TextFormField(
                  controller: _author,
                  maxLength: 40,
                  textInputAction: TextInputAction.next,
                  decoration: const InputDecoration(
                    labelText: '作者',
                    helperText: '可选',
                  ),
                  validator: (value) {
                    final text = (value ?? '').trim();
                    if (text.length > 40) return '作者最多 40 字';
                    return null;
                  },
                ),
                const SizedBox(height: 4),
                TextFormField(
                  controller: _description,
                  minLines: 3,
                  maxLines: 6,
                  maxLength: 500,
                  decoration: const InputDecoration(
                    labelText: '简介',
                    helperText: '可选',
                    alignLabelWithHint: true,
                  ),
                  validator: (value) {
                    final text = (value ?? '').trim();
                    if (text.length > 500) return '简介最多 500 字';
                    return null;
                  },
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('保存')),
      ],
    );
  }
}
