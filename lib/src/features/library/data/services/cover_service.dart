import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../../../core/storage/app_storage.dart';
import '../../../../core/storage/app_storage_constants.dart';
import '../../domain/book.dart';
import '../book_repository.dart';

/// 封面替换失败（消息可以直接展示给用户）。
class CoverException implements Exception {
  final String message;
  const CoverException(this.message);

  @override
  String toString() => message;
}

/// 更换书籍封面。
class CoverService {
  final BookRepository _bookRepository;

  CoverService({required this._bookRepository});

  /// 单张封面上限。
  static const int maxBytes = 15 * 1024 * 1024;

  /// 把 [source] 换成 [book] 的封面，返回新的相对路径。
  Future<String> replaceCover({
    required Book book,
    required File source,
  }) async {
    final extension = _extensionOf(source.path);
    if (extension == null) {
      throw const CoverException('只支持 JPG / PNG / WebP 图片');
    }

    if (!await source.exists()) {
      throw const CoverException('图片文件不见了，请重新选择');
    }

    final length = await source.length();
    if (length > maxBytes) {
      throw const CoverException('图片太大了（超过 15 MB），换一张小一点的');
    }
    if (length == 0) {
      throw const CoverException('这个文件是空的，换一张图片试试');
    }

    final fileName = '${book.fileHash}$extension';
    final dest = File('${AppStorage.coversPath}$fileName');
    await Directory(AppStorage.coversPath).create(recursive: true);

    // 用户可能恰好选了 App 自己目录里的同一张图：copy 到自身会抛异常
    final sameFile = p.equals(source.absolute.path, dest.absolute.path);
    if (!sameFile) {
      await source.copy(dest.path);
    }

    final relativePath = '${AppStorageConstants.coversDir}/$fileName';
    await _bookRepository.updateMetadata(
      bookId: book.id,
      coverPath: relativePath,
    );

    // 换过后缀（比如 png → jpg）时，旧文件不会被覆盖，要主动删
    final oldRelative = book.coverPath;
    if (oldRelative != null &&
        oldRelative.isNotEmpty &&
        oldRelative != relativePath) {
      final oldFile = File('${AppStorage.documentsPath}$oldRelative');
      try {
        if (await oldFile.exists()) await oldFile.delete();
      } catch (e) {
        // 删不掉只是多占一点空间，不该让"换封面成功"变成失败
        debugPrint('[封面] 旧封面删除失败（忽略）：$e');
      }
    }

    return relativePath;
  }

  String? _extensionOf(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return '.jpg';
    if (lower.endsWith('.png')) return '.png';
    if (lower.endsWith('.webp')) return '.webp';
    return null;
  }
}
