import 'dart:async';

import 'package:flutter/services.dart';

/// 系统内存压力的统一入口。
///
/// 原生侧在 `MainActivity.onTrimMemory` 把级别转成字符串发过来；
/// 这里只做广播，具体释放策略交给渲染层（[ReaderRenderer.releaseMemory]），
/// 避免「谁该释放什么」散落在多处。
class MemoryPressureService {
  MemoryPressureService._();

  static const MethodChannel _channel = MethodChannel('catnap/memory');
  static final StreamController<String> _controller =
      StreamController<String>.broadcast();
  static bool _initialized = false;

  /// 压力级别流：UI_HIDDEN / RUNNING_MODERATE / RUNNING_LOW / RUNNING_CRITICAL /
  /// BACKGROUND / MODERATE / COMPLETE。
  static Stream<String> get stream => _controller.stream;

  /// 幂等初始化：重复调用不会重复注册 handler。
  static void ensureInitialized() {
    if (_initialized) return;
    _initialized = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onTrimMemory') {
        final level = call.arguments is String ? call.arguments as String : 'UNKNOWN';
        _controller.add(level);
      }
      return null;
    });
  }
}
