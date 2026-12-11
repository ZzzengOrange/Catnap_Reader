import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'page_turn_session.dart';

/// 安卓的翻页动画：截图滑页。
class AndroidPageTurnSession implements PageTurnSession {
  late final AnimationController _animController;
  late Animation<Offset> _slideAnimation;

  /// 当前用于动画的位图。
  ui.Image? _screenshotData;

  bool _isAnimating = false;

  /// 本次动画是不是「下一页」（决定谁滑：位图滑出 / WebView 滑入）。
  bool _isForwardAnimation = true;

  /// 翻页序号。
  int _pageTurnToken = 0;

  /// 截图创建 / 释放计数（排查泄漏用，翻 50 页后两者应基本相等）。
  int _screenshotCreated = 0;
  int _screenshotDisposed = 0;

  AndroidPageTurnSession({
    required TickerProvider vsync,
    Duration duration = const Duration(milliseconds: 250),
  }) {
    _animController = AnimationController(vsync: vsync, duration: duration);
    // 初始给一个不动的 tween，避免 _slideAnimation 未初始化
    _slideAnimation = const AlwaysStoppedAnimation(Offset.zero);
  }

  @override
  bool get isAnimating => _isAnimating;

  @override
  void dispose() {
    debugPrint(
      '[PageTurn] screenshot created=$_screenshotCreated '
      'disposed=$_screenshotDisposed',
    );
    _screenshotData?.dispose();
    _screenshotData = null;
    _animController.dispose();
  }

  /// 按方向设置 tween。
  void _setupTween(bool isNext, bool isVertical, bool isRtl) {
    final Offset out;
    if (isVertical) {
      out = const Offset(0, -1);
    } else {
      // RTL（从右往左阅读）时「向后」是向右
      out = Offset(isRtl ? 1.0 : -1.0, 0);
    }

    final tween = isNext
        ? Tween<Offset>(begin: Offset.zero, end: out)
        : Tween<Offset>(begin: out, end: Offset.zero);

    _slideAnimation = CurvedAnimation(
      parent: _animController,
      // 先快后慢：像纸被甩出去、有惯性然后被摩擦停下。
      curve: Curves.easeOut,
    ).drive(tween);
  }

  void _safeDispose(ui.Image? image) {
    if (image == null) return;
    image.dispose();
    _screenshotDisposed++;
  }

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
  }) async {
    // ① 关了动画就直接翻页
    if (!needAnimation) {
      await onPerformPageTurn(isNext);
      return;
    }

    // ② 领一个序号，后面每一步都拿它比对
    final turnToken = ++_pageTurnToken;

    // ③ 截图（唯一「必须在翻页前」做的事）
    ui.Image? screenshot;
    try {
      screenshot = await takeScreenshot();
      if (screenshot != null) _screenshotCreated++;
    } catch (e) {
      debugPrint('[PageTurn] 截图失败：$e');
      screenshot = null;
    }

    // ④ 截图失败 → 降级成无动画翻页。
    if (screenshot == null) {
      _safeDispose(_screenshotData);
      _screenshotData = null;
      _animController.reset();
      _isAnimating = false;
      await onPerformPageTurn(isNext);
      return;
    }

    // ⑤ 截完图发现页面已卸载 / 已经有更新的翻页 → 这张图没用了
    if (!isMounted() || turnToken != _pageTurnToken) {
      _safeDispose(screenshot);
      return;
    }

    // ⑥ 就位：换图、标记动画中、设好 tween
    setState(() {
      _isForwardAnimation = isNext;
      _safeDispose(_screenshotData);
      _screenshotData = screenshot;
      _isAnimating = true;
      _setupTween(isNext, isVertical, isRtl);
      _animController.reset();
    });

    // ⑦ 真实翻页（WebView 悄悄换成新内容）
    await onPerformPageTurn(isNext);

    // ⑧ 翻页期间又有人翻页 → 放弃这次动画（截图交给 finally 之外的路径释放）
    if (!isMounted() || turnToken != _pageTurnToken) return;

    try {
      await _animController.forward();
    } catch (e) {
      debugPrint('[PageTurn] 动画中断：$e');
    } finally {
      // ⑨ 只有「我还是最新那一次」才负责清场，否则会把新动画的状态抹掉（新动画的位图也会被误 dispose）。
      if (turnToken == _pageTurnToken) {
        final finished = _screenshotData;
        _screenshotData = null;
        _isAnimating = false;
        _animController.reset();

        if (isMounted()) {
          setState(() {});
        }
        // 用完必须释放：这张图是原生内存的大头
        _safeDispose(finished);
      }
    }
  }

  @override
  Widget buildAnimatedContainer(
    BuildContext context,
    Widget child,
    Widget Function(ui.Image? screenshot) buildScreenshotContainer,
  ) {
    return Stack(
      children: [
        // ① 上一页：位图垫在底下当「静止背景」，WebView（已经是上一页）从外侧滑进来盖住它
        if (_isAnimating && !_isForwardAnimation)
          Positioned.fill(child: buildScreenshotContainer(_screenshotData)),

        // ② WebView 本体：上一页时滑入，其余情况静止
        Positioned.fill(
          child: SlideTransition(
            position: _isAnimating && !_isForwardAnimation
                ? _slideAnimation
                : const AlwaysStoppedAnimation(Offset.zero),
            child: child,
          ),
        ),

        // ③ 下一页：位图在最上层滑出去，露出底下已更新的 WebView
        if (_isAnimating && _isForwardAnimation)
          Positioned.fill(
            child: SlideTransition(
              position: _slideAnimation,
              child: buildScreenshotContainer(_screenshotData),
            ),
          ),
      ],
    );
  }
}
