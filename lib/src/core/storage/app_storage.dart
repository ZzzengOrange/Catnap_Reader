import 'package:path_provider/path_provider.dart';

/// App 私有目录的路径管理器。
class AppStorage {
  AppStorage._();

  static late String _documentsPath;
  static late String _tempPath;
  static late String _supportPath;

  /// 文档目录：书和封面放这里。
  /// **永远以 '/' 结尾**——这个约定很重要，见 §4.8。
  static String get documentsPath => _documentsPath;

  /// 临时目录：导入过程中的中转文件放这里，系统可以在需要时清掉。
  static String get tempPath => _tempPath;

  /// 支持目录：数据库、配置等辅助文件放这里。
  static String get supportPath => _supportPath;

  /// 必须在 runApp 之前 await 一次。
  static Future<void> init() async {
    final docDir = await getApplicationDocumentsDirectory();
    _documentsPath = _withTrailingSlash(docDir.path);

    final tempDir = await getTemporaryDirectory();
    _tempPath = _withTrailingSlash(tempDir.path);

    final supportDir = await getApplicationSupportDirectory();
    _supportPath = _withTrailingSlash(supportDir.path);
  }

  /// 统一补上结尾斜杠，避免调用方一会儿拼一个、一会儿漏一个。
  static String _withTrailingSlash(String path) {
    return path.endsWith('/') ? path : '$path/';
  }
}