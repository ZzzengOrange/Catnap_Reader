import 'dart:io';

import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../storage/app_storage.dart';

part 'cover_file_provider.g.dart';

/// 按相对路径查封面文件（带缓存）。
///
/// ★ 这是一个带参数的 provider（Riverpod 叫 family）。
/// 写法就是在函数签名里多加一个参数 `String? relativePath`。
/// 每次用不同的参数调用 `coverFileProvider(path)`，会得到**独立的缓存条目**。
///
/// 这样设计的好处：
/// ① 磁盘 I/O（file.exists()）只做一次，之后走缓存
/// ② 组件销毁后（autoDispose）自动清理，不会无限增长
/// ③ 文件被删掉时，只要 `ref.invalidate(coverFileProvider(path))` 就能刷新
@riverpod
Future<File?> coverFile(CoverFileRef ref, String? relativePath) async {
  if (relativePath == null || relativePath.isEmpty) {
    return null;
  }

  try {
    // 路径里可能有空格/中文（SAF 给回来的路径是编码过的），先解码
    final decodedPath = Uri.decodeFull(relativePath);
    // 相对路径 → 绝对路径：拼上 App 私有目录前缀
    // （documentsPath 保证以 '/' 结尾，见 AppStorage._withTrailingSlash）
    final file = File('${AppStorage.documentsPath}$decodedPath');
    final exists = await file.exists();
    return exists ? file : null;
  } catch (_) {
    // 路径非法或文件不可访问时，返回 null（调用方会显示占位图）
    return null;
  }
}
