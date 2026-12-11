import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../../core/errors/user_facing_error.dart';
import '../../../core/storage/app_storage.dart';
import '../../../core/storage/app_storage_constants.dart';
import '../domain/book.dart';
import 'book_repository.dart';
import 'epub_import_workers.dart';

/// 导入失败。
class ImportException implements Exception {
  final String message;
  const ImportException(this.message);

  @override
  String toString() => message;
}

/// EPUB 导入器。
class EpubImporter {
  final BookRepository _repository;

  EpubImporter({required this._repository});

  /// 导入一个 EPUB 文件。
  Future<Book> import(File sourceFile, {String? originalFileName}) async {
    // ── ① 算哈希（后台 isolate：大文件可能要几百毫秒）──
    final fileHash = await compute(
      EpubImportWorkers.calculateFileHash,
      sourceFile.path,
    );

    // ── ② 查重 ── 注意：唯一索引只会「拒绝重复」，它不会自动去重。
    if (await _repository.bookExistsAndNotDeleted(fileHash)) {
      throw const ImportException('这本书已经在书架里了');
    }

    final targetPath = '${AppStorage.booksPath}$fileHash.epub';

    // 目录在 main() 里已经 ensureDirs 过了，这里直接写
    await sourceFile.copy(targetPath);

    // 从这里开始，磁盘上已经有了「我们的」文件。
    String? absoluteCoverPath;

    try {
      // ── ④ 解析元数据（后台 isolate）──
      final parseResult = await compute(
        EpubImportWorkers.parseEpub,
        ParseParams(
          filePath: targetPath,
          // 文件夹导入时缓存名是 UUID，必须用原始文件名兜底，否则书名会变成一串 hash。
          originalFileName: originalFileName ?? p.basename(sourceFile.path),
        ),
      );

      // ── ⑤ 抽封面（非关键：失败了就只是没封面）──
      absoluteCoverPath = await _extractCover(
        targetPath,
        fileHash,
        parseResult.coverHref,
      );

      // ── ⑥ 落库 ──
      final book = await _persist(
        fileHash: fileHash,
        absoluteEpubPath: targetPath,
        absoluteCoverPath: absoluteCoverPath,
        parseResult: parseResult,
        originalFileName: p.basename(sourceFile.path),
      );

      // ── ⑦ 成功 ──
      return book;
    } catch (e) {
      // 补偿清理：把 ③ 和 ⑤ 写下的文件删掉 注意这里传的是绝对路径，而且用的方法名就叫 _deleteAbsoluteFile，签名和文档都写明了「我只接受绝对路径」。
      await _deleteAbsoluteFile(targetPath);
      if (absoluteCoverPath != null) {
        await _deleteAbsoluteFile(absoluteCoverPath);
      }

      // 重新抛出，让上层决定怎么提示用户
      if (e is ImportException) rethrow;
      debugPrint('导入失败（原始异常）：$e');
      throw ImportException(userMessageFor(e));
    }
  }

  // ⑤ 抽封面

  /// 从 EPUB 里抽出封面图，写进 covers 目录。
  Future<String?> _extractCover(
    String absoluteEpubPath,
    String fileHash,
    String? coverHrefInZip,
  ) async {
    if (coverHrefInZip == null || coverHrefInZip.isEmpty) return null;

    try {
      final inputStream = InputFileStream(absoluteEpubPath);
      try {
        final archive = ZipDecoder().decodeStream(inputStream);
        final coverFile = archive.findFile(coverHrefInZip);
        if (coverFile == null) return null;

        final extension = _imageExtension(coverHrefInZip);
        final absolutePath = '${AppStorage.coversPath}$fileHash$extension';

        await File(absolutePath).writeAsBytes(coverFile.content as List<int>);
        return absolutePath;
      } finally {
        inputStream.close();
      }
    } catch (e) {
      // 封面是「锦上添花」，抽不出来不该让整个导入失败
      debugPrint('封面抽取失败（忽略）：$e');
      return null;
    }
  }

  String _imageExtension(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return '.jpg';
    if (lower.endsWith('.png')) return '.png';
    if (lower.endsWith('.gif')) return '.gif';
    if (lower.endsWith('.webp')) return '.webp';
    if (lower.endsWith('.bmp')) return '.bmp';
    return '.jpg'; // 兜底
  }

  // ⑥ 落库

  Future<Book> _persist({
    required String fileHash,
    required String absoluteEpubPath,
    required String? absoluteCoverPath,
    required ParseResult parseResult,
    required String originalFileName,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;

    final relativeEpubPath =
        '${AppStorageConstants.booksDir}/${p.basename(absoluteEpubPath)}';

    final relativeCoverPath = absoluteCoverPath == null
        ? null
        : '${AppStorageConstants.coversDir}/${p.basename(absoluteCoverPath)}';

    final existing = await _repository.getBookByHash(fileHash);

    final Book book;
    if (existing != null) {
      book = existing
        ..title = parseResult.title
        ..author = parseResult.author
        ..authors = [parseResult.author]
        ..description = parseResult.description
        ..epubVersion = parseResult.epubVersion
        ..totalChapters = parseResult.totalChapters
        ..filePath = relativeEpubPath
        // 封面这次没抽出来就保留旧的（文件可能还在）
        ..coverPath = relativeCoverPath ?? existing.coverPath
        ..isDeleted = false
        ..updatedAt = now;
    } else {
      book = Book()
        ..fileHash = fileHash
        ..title = parseResult.title
        ..author = parseResult.author
        ..authors = [parseResult.author]
        ..description = parseResult.description
        ..epubVersion = parseResult.epubVersion
        ..totalChapters = parseResult.totalChapters
        ..filePath =
            relativeEpubPath // ← 相对
        ..coverPath =
            relativeCoverPath // ← 相对
        ..createdAt = now
        ..updatedAt = now;
    }

    // Repository 内部已经包了 writeTxn
    await _repository.saveBook(book);

    return book;
  }

  // 补偿清理

  /// 删除一个文件。
  Future<void> _deleteAbsoluteFile(String absolutePath) async {
    // debug 构建下，传错路径当场就会 assert 失败 —— 比线上静默失败好一万倍
    assert(
      p.isAbsolute(absolutePath),
      '_deleteAbsoluteFile 只接受绝对路径，收到的是：$absolutePath',
    );

    try {
      final file = File(absolutePath);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (e) {
      // 清理失败不该掩盖真正的错误，所以只打印不抛
      debugPrint('清理文件失败（$absolutePath）：$e');
    }
  }
}
