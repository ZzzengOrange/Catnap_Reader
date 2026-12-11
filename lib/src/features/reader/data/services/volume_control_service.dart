import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 音量键翻页的桥接层。
class VolumeControlService {
  const VolumeControlService._();

  /// 频道名。
  static const String methodChannelName = 'catnap/volume_control';
  static const String eventChannelName = 'catnap/volume_events';

  static const MethodChannel _methodChannel = MethodChannel(methodChannelName);
  static const EventChannel _eventChannel = EventChannel(eventChannelName);

  static bool get isSupported => !kIsWeb && Platform.isAndroid;

  /// 打开拦截。
  static Future<void> enableInterception() async {
    if (!isSupported) return;
    try {
      await _methodChannel.invokeMethod<void>('enableInterception');
    } on PlatformException catch (e) {
      debugPrint('[volume] 开启拦截失败：${e.message}');
    } on MissingPluginException {
      debugPrint('[volume] 原生插件未注册（预期只在 Android 出现）');
    }
  }

  /// 关闭拦截 —— 必须记得还回去。
  static Future<void> disableInterception() async {
    if (!isSupported) return;
    try {
      await _methodChannel.invokeMethod<void>('disableInterception');
    } on PlatformException catch (e) {
      debugPrint('[volume] 关闭拦截失败：${e.message}');
    } on MissingPluginException {
      // 忽略：引擎已经销毁
    }
  }

  /// 音量键事件流。
  static Stream<String> get volumeKeyEvents {
    if (!isSupported) return const Stream<String>.empty();
    return _eventChannel.receiveBroadcastStream().map(
      (event) => event?.toString() ?? '',
    );
  }
}
