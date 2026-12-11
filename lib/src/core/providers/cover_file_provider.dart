import 'dart:io';

import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../storage/app_storage.dart';

part 'cover_file_provider.g.dart';

/// 按相对路径查封面文件（带缓存）。
@riverpod
Future<File?> coverFile(CoverFileRef ref, String? relativePath) async {
  if (relativePath == null || relativePath.isEmpty) {
    return null;
  }

  try {
    // 路径里可能有空格/中文（SAF 给回来的路径是编码过的），先解码
    final decodedPath = Uri.decodeFull(relativePath);
    // 相对路径 → 绝对路径：拼上 App 私有目录前缀
    final file = File('${AppStorage.documentsPath}$decodedPath');
    final exists = await file.exists();
    return exists ? file : null;
  } catch (_) {
    // 路径非法或文件不可访问时，返回 null（调用方会显示占位图）
    return null;
  }
}
