import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart' as launcher;

/// `url_launcher` 的一层薄包装。
class UrlLauncher {
  const UrlLauncher._();

  /// 用系统浏览器打开（不是 App 内的 Custom Tab / WebView）。
  static Future<void> launch(Uri uri) async {
    final ok = await launcher.launchUrl(
      uri,
      mode: launcher.LaunchMode.externalApplication,
    );
    if (!ok) {
      debugPrint('[link] 无法打开：$uri（没有应用能处理这个 scheme）');
    }
  }

  /// 有没有应用能处理这个 scheme。
  static Future<bool> canLaunch(Uri uri) async {
    try {
      return await launcher.canLaunchUrl(uri);
    } catch (e) {
      // 某些平台（桌面 / 测试环境）没有实现这个方法
      debugPrint('[link] canLaunchUrl 失败（按不可打开处理）：$e');
      return false;
    }
  }
}
