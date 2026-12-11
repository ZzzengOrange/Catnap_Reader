import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../../../core/errors/user_facing_error.dart';
import '../../../../core/file_handling/backup_bridge.dart';
import '../../../../core/storage/app_storage.dart';
import '../../../../core/storage/app_storage_constants.dart';
import '../../../reader/data/bookmark_repository.dart';
import '../../../reader/domain/bookmark.dart';
import '../../domain/book.dart';
import '../book_repository.dart';

/// 导出结果（sealed：调用方 switch 时编译器保证穷尽）。
sealed class ExportResult {
  const ExportResult();
}

/// 导出成功。
final class ExportSuccess extends ExportResult {
  final String path;
  final int books;
  final int covers;
  final int bookmarks;

  const ExportSuccess({
    required this.path,
    required this.books,
    required this.covers,
    required this.bookmarks,
  });
}

/// 导出失败。
final class ExportFailure extends ExportResult {
  final String message;
  const ExportFailure(this.message);
}

/// 把书库导出成自包含文件夹（books/ + covers/ + shelf.json）。
class ExportBackupService {
  final BookRepository _bookRepository;
  final BookmarkRepository _bookmarkRepository;

  ExportBackupService({
    required this._bookRepository,
    required this._bookmarkRepository,
  });

  /// 临时工作目录的父目录（导出成功后会被删掉）。
  static const String _tempSubdir = 'catnap_export';

  /// 非 Android 平台的落盘目录（相对 documentsPath）。
  static const String _fallbackDir = 'backups';

  /// 把整个书库导出成一个自包含的文件夹。
  Future<ExportResult> exportLibraryAsFolder() async {
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final backupName = 'catnap-backup-$timestamp';

    Directory? tempRoot;
    try {
      // 1. 从数据库取数据 ────────────────────────────────────── getAllBooks() 已过滤软删除：被"删掉"的书不进备份。
      final books = await _bookRepository.getAllBooks();
      final exportedHashes = books.map((b) => b.fileHash).toSet();
      final allBookmarks = await _bookmarkRepository.getAllBookmarks();
      final bookmarks = allBookmarks
          .where((b) => exportedHashes.contains(b.fileHash))
          .toList(growable: false);

      // 2. 建临时目录与子目录
      tempRoot = Directory(
        p.join(AppStorage.tempPath, _tempSubdir, backupName),
      );
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
      final booksOut = await Directory(
        p.join(tempRoot.path, AppStorageConstants.booksDir),
      ).create(recursive: true);
      final coversOut = await Directory(
        p.join(tempRoot.path, AppStorageConstants.coversDir),
      ).create(recursive: true);

      // 3. 逐本复制物理文件（零内存）
      var copiedBooks = 0;
      var copiedCovers = 0;

      for (final book in books) {
        final epub = File('${AppStorage.booksPath}${book.fileHash}.epub');
        if (await epub.exists()) {
          await epub.copy(p.join(booksOut.path, '${book.fileHash}.epub'));
          copiedBooks++;
        } else {
          debugPrint('[ExportBackup] 找不到 EPUB，跳过：${epub.path}');
        }

        final cover = await _findCoverFile(book);
        if (cover != null) {
          await cover.copy(p.join(coversOut.path, p.basename(cover.path)));
          copiedCovers++;
        }
      }

      // 4. 写 shelf.json
      await File(
        p.join(tempRoot.path, AppStorageConstants.shelfFile),
      ).writeAsString(
        jsonEncode(_shelfToMap(books: books, bookmarks: bookmarks)),
      );

      // 5. 交付
      if (!kIsWeb && Platform.isAndroid) {
        // 交给原生：MediaStore 写入公共 Downloads（分区存储的正路）
        final published = await BackupBridge.publishToDownloads(
          sourceDir: tempRoot.path,
          relativePath: 'catnap/$backupName',
        );
        return ExportSuccess(
          path: published.path,
          books: copiedBooks,
          covers: copiedCovers,
          bookmarks: bookmarks.length,
        );
      }

      // 其它平台：落到 App 文档目录的 backups/ 下（可被系统文件 App 访问）
      final dest = Directory(
        p.join(AppStorage.documentsPath, _fallbackDir, backupName),
      );
      if (await dest.exists()) {
        await dest.delete(recursive: true);
      }
      await Directory(dest.parent.path).create(recursive: true);
      await _moveDirectory(tempRoot, dest);
      tempRoot = null; // 已经搬走，finally 不要再删

      return ExportSuccess(
        path: dest.path,
        books: copiedBooks,
        covers: copiedCovers,
        bookmarks: bookmarks.length,
      );
    } on BackupBridgeException catch (e) {
      debugPrint('[ExportBackup] 原生导出失败：$e');
      return ExportFailure(e.message);
    } on FileSystemException catch (e) {
      debugPrint('[ExportBackup] 文件系统错误：$e');
      return ExportFailure(userMessageFor(e));
    } catch (e, st) {
      debugPrint('[ExportBackup] 未预期的错误：$e\n$st');
      return ExportFailure(userMessageFor(e));
    } finally {
      // Android：临时目录只是"中转站"，发布完就没用了。
      if (tempRoot != null) {
        try {
          if (await tempRoot.exists()) {
            await tempRoot.delete(recursive: true);
          }
        } catch (e) {
          debugPrint('[ExportBackup] 清理临时目录失败（忽略）：$e');
        }
      }
    }
  }

  /// 找封面文件：先信数据库里的 `coverPath`，再按常见后缀兜底。
  Future<File?> _findCoverFile(Book book) async {
    final relative = book.coverPath;
    if (relative != null && relative.isNotEmpty) {
      final file = File('${AppStorage.documentsPath}$relative');
      if (await file.exists()) return file;
    }

    for (final ext in const ['jpg', 'png', 'jpeg', 'webp', 'gif', 'bmp']) {
      final file = File('${AppStorage.coversPath}${book.fileHash}.$ext');
      if (await file.exists()) return file;
    }
    return null;
  }

  /// 跨目录"搬家"。
  Future<void> _moveDirectory(Directory source, Directory dest) async {
    try {
      await source.rename(dest.path);
      return;
    } on FileSystemException {
      // 继续走复制
    }

    await dest.create(recursive: true);
    await for (final entity in source.list(recursive: true)) {
      final relative = p.relative(entity.path, from: source.path);
      final target = p.join(dest.path, relative);
      if (entity is Directory) {
        await Directory(target).create(recursive: true);
      } else if (entity is File) {
        await Directory(p.dirname(target)).create(recursive: true);
        await entity.copy(target);
      }
    }
    await source.delete(recursive: true);
  }

  // JSON 序列化

  Map<String, dynamic> _shelfToMap({
    required List<Book> books,
    required List<Bookmark> bookmarks,
  }) => {
    // 版本号：将来格式演进时，导入端可以据此拒绝"更新的版本"
    'version': 1,
    'app': 'catnap',
    'exportedAt': DateTime.now().millisecondsSinceEpoch,
    'books': books.map(_bookToMap).toList(),
    'bookmarks': bookmarks.map(_bookmarkToMap).toList(),
  };

  /// 序列化 [Book]。
  Map<String, dynamic> _bookToMap(Book b) => {
    'fileHash': b.fileHash,
    'title': b.title,
    'author': b.author,
    'authors': b.authors,
    'description': b.description,
    'epubVersion': b.epubVersion,
    'totalChapters': b.totalChapters,
    'currentChapterIndex': b.currentChapterIndex,
    'readingProgress': b.readingProgress,
    'chapterScrollPosition': b.chapterScrollPosition,
    'lastOpenedDate': b.lastOpenedDate,
    'isFinished': b.isFinished,
    'createdAt': b.createdAt,
    'updatedAt': b.updatedAt,
    'isDeleted': b.isDeleted,
  };

  /// 序列化 [Bookmark]（排除自增 id）。
  Map<String, dynamic> _bookmarkToMap(Bookmark b) => {
    'fileHash': b.fileHash,
    'spineIndex': b.spineIndex,
    'anchorId': b.anchorId,
    'scrollRatio': b.scrollRatio,
    'excerpt': b.excerpt,
    'chapterTitle': b.chapterTitle,
    'createdAt': b.createdAt,
  };
}
