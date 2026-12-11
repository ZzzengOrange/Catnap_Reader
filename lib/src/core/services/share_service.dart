import 'package:flutter/services.dart';

/// 书籍分享：走原生 ACTION_SEND。
///
/// 为什么不用 share_plus：它依赖 win32 ^5.5.3，与现有 file_picker 13（win32 ^6.3.0）
/// 无法共存；降级 file_picker 会影响导入链路。这里用 20 行原生代码换掉一个依赖冲突。
class ShareService {
  ShareService._();

  static const MethodChannel _channel = MethodChannel('catnap/share');

  /// 分享本地文件；[path] 必须是绝对路径。
  static Future<bool> shareFile({
    required String path,
    required String title,
    String mime = 'application/epub+zip',
  }) async {
    final ok = await _channel.invokeMethod<bool>('shareFile', {
      'path': path,
      'title': title,
      'mime': mime,
    });
    return ok ?? false;
  }
}
