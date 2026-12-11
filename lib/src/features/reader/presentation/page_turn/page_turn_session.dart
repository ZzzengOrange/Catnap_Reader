import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// 翻页动画的策略接口。
abstract class PageTurnSession {
  /// 执行一次翻页（含动画）。
  Future<void> perform({
    required bool needAnimation,
    required bool isNext,
    required bool isVertical,
    required bool isRtl,
    required Future<ui.Image?> Function() takeScreenshot,
    required Future<void> Function(bool isNext) onPerformPageTurn,
    required void Function(VoidCallback) setState,
    required bool Function() isMounted,
  });

  /// 当前是否正在播动画。
  bool get isAnimating;

  /// 把 [child]（WebView 区域）包进带动画的容器里。
  Widget buildAnimatedContainer(
    BuildContext context,
    Widget child,
    Widget Function(ui.Image? screenshot) buildScreenshotContainer,
  );

  /// 释放动画资源（`AnimationController` + 残留位图）。
  void dispose();
}
