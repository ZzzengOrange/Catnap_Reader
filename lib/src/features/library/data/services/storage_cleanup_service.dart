import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../../../core/storage/app_storage.dart';
import '../book_repository.dart';

/// 清理"数据库里已经没有记录"的物理文件。
class StorageCleanupService {
  final BookRepository _bookRepository;

  StorageCleanupService({required this._bookRepository});

  /// 扫描并删除孤儿文件，返回删除的数量。
  Future<int> cleanOrphanFiles() async {
    final validHashes = await _bookRepository
        .getAllFileHashesIncludingSoftDeleted();

    var deleted = 0;
    deleted += await _cleanDirectory(AppStorage.booksPath, validHashes);
    deleted += await _cleanDirectory(AppStorage.coversPath, validHashes);
    return deleted;
  }

  Future<int> _cleanDirectory(String dirPath, Set<String> validHashes) async {
    final dir = Directory(dirPath);
    if (!await dir.exists()) return 0;

    var deleted = 0;
    await for (final entity in dir.list()) {
      if (entity is! File) continue;

      // books/{hash}.epub / covers/{hash}.jpg —— 文件名去掉后缀就是 hash
      final hash = p.basenameWithoutExtension(entity.path);
      if (hash.isEmpty) continue;
      if (validHashes.contains(hash)) continue;

      try {
        await entity.delete();
        deleted++;
        debugPrint('[Cleanup] 删除孤儿文件：${entity.path}');
      } on FileSystemException {
        // 文件被占用 / 不可访问 —— 静默跳过，下次再说
      }
    }
    return deleted;
  }
}
