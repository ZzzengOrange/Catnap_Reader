import 'package:flutter/services.dart';

/// 阅读页屏幕常亮。
///
/// 用原生 `FLAG_KEEP_SCREEN_ON` 而不是 wakelock_plus：后者依赖 package_info_plus，
/// 与当前项目的 Gradle 插件配置不兼容（构建报 kotlin-android 插件缺失）。
/// 这里只做一件事：开关当前窗口的标志位，退出/切后台必须关闭。
class ScreenAwakeService {
  ScreenAwakeService._();

  static const MethodChannel _channel = MethodChannel('catnap/screen');

  static Future<void> setKeepScreenOn(bool on) async {
    try {
      await _channel.invokeMethod<bool>('keepScreenOn', {'on': on});
    } on MissingPluginException {
      // 非 Android 平台或测试环境：忽略
    }
  }
}
