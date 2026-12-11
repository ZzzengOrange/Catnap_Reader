import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'page_turn_session.dart';

/// 不播动画的翻页策略。
class NoopPageTurnSession implements PageTurnSession {
  @override
  bool get isAnimating => false;

  @override
  Future<void> perform({
    required bool needAnimation,
    required bool isNext,
    required bool isVertical,
    required bool isRtl,
    required Future<ui.Image?> Function() takeScreenshot,
    required Future<void> Function(bool isNext) onPerformPageTurn,
    required void Function(VoidCallback) setState,
    required bool Function() isMounted,
  }) {
    // 不截图、不动画，直接翻页。
    return onPerformPageTurn(isNext);
  }

  @override
  Widget buildAnimatedContainer(
    BuildContext context,
    Widget child,
    Widget Function(ui.Image? screenshot) buildScreenshotContainer,
  ) {
    return child;
  }

  @override
  void dispose() {}
}
