import 'package:flutter/services.dart';

/// 设备能力：低端机判定。
///
/// 为什么不用 RAM 大小猜：`isLowRamDevice()` 读的是厂商配置的 `ro.config.low_ram`，
/// 1–2GB 机型可能不开、3GB 机型也可能开。只能问系统。
class DeviceCapabilityService {
  DeviceCapabilityService._();

  static const MethodChannel _channel = MethodChannel('catnap/memory');

  /// 测试用强制开关：`--dart-define=CATNAP_FORCE_LOW_RAM=true`。
  static const bool _forceLowRam = bool.fromEnvironment('CATNAP_FORCE_LOW_RAM');

  static bool _lowRam = false;

  static bool get isLowRam => _lowRam;

  /// 启动时调用一次（main 里 await），之后同步读取。
  static Future<void> load() async {
    if (_forceLowRam) {
      _lowRam = true;
      return;
    }
    try {
      _lowRam = await _channel.invokeMethod<bool>('isLowRamDevice') ?? false;
    } on PlatformException {
      _lowRam = false;
    } on MissingPluginException {
      _lowRam = false;
    }
  }
}
