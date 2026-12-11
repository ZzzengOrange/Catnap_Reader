import 'dart:async';

import 'package:flutter/services.dart';

/// 文件夹里的一个 EPUB 副本（已复制到缓存）。
class FolderEpubFile {
  const FolderEpubFile({
    required this.name,
    required this.path,
    required this.size,
  });

  final String name;

  /// 缓存里的绝对路径；导入完成后由调用方清理。
  final String path;
  final int size;
}

/// 一次目录扫描的结果。
class FolderPickResult {
  const FolderPickResult({
    this.cancelled = false,
    this.error,
    this.files = const [],
    this.hidden = 0,
    this.unsupported = 0,
    this.unreadable = 0,
    this.dirs = 0,
  });

  final bool cancelled;
  final String? error;
  final List<FolderEpubFile> files;

  /// 被跳过的计数：隐藏文件、非 EPUB、读不了的文件。
  final int hidden;
  final int unsupported;
  final int unreadable;
  final int dirs;

  bool get isEmpty => files.isEmpty;
}

/// 批量导入的汇总。
class FolderImportSummary {
  const FolderImportSummary({
    required this.imported,
    required this.duplicates,
    required this.failed,
  });

  final int imported;
  final int duplicates;
  final int failed;

  int get total => imported + duplicates + failed;
}

/// 文件夹导入：原生 SAF 选目录 + 递归扫描，Dart 侧负责展示与批量导入。
class FolderImportService {
  FolderImportService._();

  static const MethodChannel _channel = MethodChannel('catnap/folder_import');

  /// 拉起系统目录选择器；用户取消返回 [FolderPickResult.cancelled]。
  static Future<FolderPickResult> pickFolder() async {
    try {
      final raw = await _channel
          .invokeMapMethod<String, dynamic>('pickFolder')
          .timeout(const Duration(seconds: 45));
      if (raw == null) return const FolderPickResult(cancelled: true);

      if (raw['cancelled'] == true) return const FolderPickResult(cancelled: true);
      final error = raw['error'] as String?;
      if (error != null) return FolderPickResult(error: error);

      final files = <FolderEpubFile>[];
      final list = raw['files'];
      if (list is List) {
        for (final item in list) {
          if (item is Map) {
            files.add(
              FolderEpubFile(
                name: '${item['name']}',
                path: '${item['path']}',
                size: (item['size'] as num?)?.toInt() ?? 0,
              ),
            );
          }
        }
      }
      return FolderPickResult(
        files: files,
        hidden: (raw['hidden'] as num?)?.toInt() ?? 0,
        unsupported: (raw['unsupported'] as num?)?.toInt() ?? 0,
        unreadable: (raw['unreadable'] as num?)?.toInt() ?? 0,
        dirs: (raw['dirs'] as num?)?.toInt() ?? 0,
      );
    } on TimeoutException {
      return const FolderPickResult(error: '选择文件夹超时，请重试');
    } on PlatformException catch (e) {
      return FolderPickResult(error: e.message ?? '打开文件夹失败');
    } on MissingPluginException {
      return const FolderPickResult(error: '当前平台不支持文件夹导入');
    }
  }
}
