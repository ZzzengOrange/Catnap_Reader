import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 翻页动画的「结构契约」测试。
void main() {
  const sessionPath =
      'lib/src/features/reader/presentation/page_turn/android_page_turn_session.dart';

  late String source;

  setUpAll(() {
    source = File(sessionPath).readAsStringSync();
  });

  test('世代号在「截图后 / 动画前 / finally」三处校验', () {
    // 声明 + 自增
    expect(source, contains('int _pageTurnToken = 0;'));
    expect(source, contains('++_pageTurnToken'));

    // 三处使用（截图后、动画前、finally 里）
    final checks = 'turnToken != _pageTurnToken'.allMatches(source).length;
    expect(checks, greaterThanOrEqualTo(2), reason: '至少要在「截图后」和「动画前」各校验一次');
    expect(
      source,
      contains('if (turnToken == _pageTurnToken)'),
      reason: 'finally 里只有最新那次能清场，否则会抹掉新动画的状态',
    );
  });

  test('ui.Image 的每条路径都释放（截图 / 替换 / 失败 / 结束 / dispose）', () {
    // 1) dispose() 里
    expect(source, contains('_screenshotData?.dispose();'));
    // 2) 统一的 _safeDispose（替换旧图、丢弃过期截图、动画结束）
    final safeDisposeCalls = '_safeDispose('.allMatches(source).length;
    expect(
      safeDisposeCalls,
      greaterThanOrEqualTo(4),
      reason: '截图替换 / 过期丢弃 / 动画结束 / 截图失败都要释放',
    );
    // 3) dispose 里同时释放 AnimationController
    expect(source, contains('_animController.dispose();'));
  });

  test('截图失败时降级为无动画翻页', () {
    expect(source, contains('if (screenshot == null)'), reason: '截图失败必须走降级分支');
    // 降级分支里必须照常翻页
    final failBlockStart = source.indexOf('if (screenshot == null)');
    final failBlock = source.substring(failBlockStart, failBlockStart + 400);
    expect(
      failBlock,
      contains('onPerformPageTurn(isNext)'),
      reason: '动画是锦上添花，翻页是核心功能',
    );
    expect(failBlock, contains('_isAnimating = false'));
  });

  test('动画开关关闭时不截图、直接翻页', () {
    final index = source.indexOf('if (!needAnimation)');
    expect(index, greaterThan(-1));
    final block = source.substring(index, index + 120);
    expect(block, contains('onPerformPageTurn(isNext)'));
    expect(block, isNot(contains('takeScreenshot')));
  });

  test('上一页 / 下一页的图层顺序相反', () {
    // 上一页：截图垫底（出现在 Stack 的前面），WebView 滑入
    expect(source, contains('_isAnimating && !_isForwardAnimation'));
    // 下一页：截图在最上层滑出
    expect(source, contains('_isAnimating && _isForwardAnimation'));
    // 动画曲线要一致（先快后慢）
    expect(source, contains('Curves.easeOut'));
  });
}
