import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

/// WebView 引擎预热：只建一个空 WebView 并 `run()`，**不与任何页面交接**。
///
/// 参考 lumina 的 `main.dart` 用法，但改成「书架首帧之后」才触发：
/// 启动阶段 Rust 运行时与 Isar 打开已经在抢主线程/IO，此时再建 WebView
/// 会让冷启动变慢；等书架画完再预热，用户点进书时引擎已就绪。
///
/// 开关：`--dart-define=CATNAP_WARMUP=true` 开启。
///
/// **默认关**。2026-12-06 冷启动 5 次 A/B（renderer 创建 → 三帧装载完成）：
///   开：364 / 410 / 374 / 364 / 377 ms（中位 377）
///   关：485 / 421 / 407 / 430 / 438 ms（中位 430）
/// 差值中位 ≈53ms（约 12%），低于"值得常驻一个空 WebView"的阈值（100ms）。
/// 高端机型或实测首开明显偏慢时再打开。
const bool _kWarmupEnabled = bool.fromEnvironment(
  'CATNAP_WARMUP',
  defaultValue: false,
);

HeadlessInAppWebView? _engineWarmup;

/// 幂等：多次调用只建一次。
void preWarmWebViewEngine() {
  if (!_kWarmupEnabled || _engineWarmup != null) return;
  final headless = HeadlessInAppWebView(
    initialSettings: InAppWebViewSettings(javaScriptEnabled: true),
    onWebViewCreated: (_) => debugPrint('[warmup] WebView 引擎已预热'),
  );
  _engineWarmup = headless;
  unawaited(headless.run());
}
