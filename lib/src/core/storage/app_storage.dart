import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'app_storage_constants.dart';

/// App 私有目录的路径管理器。
class AppStorage {
  AppStorage._();

  static late String _documentsPath;
  static late String _tempPath;
  static late String _supportPath;

  /// 文档目录（永远以 '/' 结尾）
  static String get documentsPath => _documentsPath;

  /// 临时目录（永远以 '/' 结尾）
  static String get tempPath => _tempPath;

  /// 支持目录（永远以 '/' 结尾）
  static String get supportPath => _supportPath;

  // 新增：绝对路径常量

  /// 存放 EPUB 的目录，绝对路径，永远以 '/' 结尾。
  static String get booksPath =>
      '$_documentsPath${AppStorageConstants.booksDir}/';

  /// 存放封面的目录，绝对路径，永远以 '/' 结尾。
  static String get coversPath =>
      '$_documentsPath${AppStorageConstants.coversDir}/';

  // 初始化

  static Future<void> init() async {
    final docDir = await getApplicationDocumentsDirectory();
    _documentsPath = _withTrailingSlash(docDir.path);

    final tempDir = await getTemporaryDirectory();
    _tempPath = _withTrailingSlash(tempDir.path);

    final supportDir = await getApplicationSupportDirectory();
    _supportPath = _withTrailingSlash(supportDir.path);
  }

  static Future<void> ensureDirs() async {
    for (final path in [booksPath, coversPath]) {
      final dir = Directory(path);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
    }
  }

  static String _withTrailingSlash(String path) {
    return path.endsWith('/') ? path : '$path/';
  }
}
