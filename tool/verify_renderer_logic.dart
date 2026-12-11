// 分页几何纯函数的验证（不需要 flutter_tester）。
//
//   dart run tool/verify_renderer_logic.dart
//
// 这里的公式与 lib/src/web/reader_script.dart 的 JS 实现一一对应：
//   pageStep / calculatePageCount(bySpan & byScroll) / calculateScrollOffset /
//   calculateCurrentPageIndex
// 两侧必须同式，否则会出现「UI 说第 N 页、页面停在第 N-1 页」并让进度存错页。
// JS 侧的行为由 `node tool/verify_reader_js.mjs` 守，本脚本守 Dart 侧与两者的同源性。

import 'package:catnap/src/features/reader/presentation/renderer/renderer_math.dart';

int _passed = 0;

void check(bool condition, String name) {
  if (!condition) {
    throw StateError('FAIL: $name');
  }
  _passed++;
}

void main() {
  // 实测值来自 12-05 真机：safeWidth=320、长章 105 页、scrollWidth=33600
  const step = 320.0;

  // ① pageStep：gap=0 时等于一屏宽
  check(pageStep(safeSize: step) == 320.0, 'pageStep 无 gap');
  check(pageStep(safeSize: step, columnGap: 0) == 320.0, 'pageStep gap=0');
  check(pageStep(safeSize: 300, columnGap: 8) == 308.0, 'pageStep 带 gap');

  // ② 两种页数算法 + 互校
  check(
    pageCountBySpan(span: 960, step: step) == 3,
    'bySpan：960/320=3',
  );
  check(
    pageCountBySpan(span: 960.4, step: step) == 3,
    'bySpan：浮点误差不上浮',
  );
  check(
    pageCountBySpan(span: 0, step: step) == 1,
    'bySpan：空文档至少 1 页',
  );
  check(
    pageCountByScroll(maxScroll: 640, step: step) == 3,
    'byScroll：640/320+1=3',
  );
  check(
    pageCountByScroll(maxScroll: -5, step: step) == 1,
    'byScroll：负 maxScroll 夹到 0',
  );

  check(resolvePageCount(bySpan: 3, byScroll: 3) == 3, '互校：一致');
  check(
    resolvePageCount(bySpan: 105, byScroll: 104) == 105,
    '互校：byScroll 少 1 时取 byScroll+1',
  );
  check(
    resolvePageCount(bySpan: 6, byScroll: 3) == 4,
    '互校：bySpan 明显偏大时取 byScroll+1',
  );
  check(resolvePageCount(bySpan: 0, byScroll: 0) == 1, '互校：下限 1');

  // ③ 页码 ↔ 偏移
  check(pageOffset(0, step) == 0.0, 'offset：第 0 页');
  check(pageOffset(2, step) == 640.0, 'offset：第 2 页');
  check(
    pageIndexFromScroll(scroll: 640, step: step, pageCount: 3) == 2,
    'index：整页对齐',
  );
  check(
    pageIndexFromScroll(scroll: 0, step: step, pageCount: 3) == 0,
    'index：起点',
  );
  // 半页偏移（实测 1031 = 3*320 + 71）仍算第 3 页，但页面会露出两列边缘 ——
  // 这正是「touch-action 漏配在 body」的症状，公式本身只负责映射。
  check(
    pageIndexFromScroll(scroll: 1031, step: step, pageCount: 6) == 3,
    'index：半页偏移落到最近页',
  );
  check(
    pageIndexFromScroll(scroll: 100000, step: step, pageCount: 3) == 2,
    'index：越界夹到末页',
  );
  check(
    pageIndexFromScroll(scroll: -100, step: step, pageCount: 3) == 0,
    'index：负数夹到 0',
  );

  // ④ 回环：p in 0..N-1 → offset → index 必须回到 p
  for (var p = 0; p < 105; p++) {
    final idx = pageIndexFromScroll(
      scroll: pageOffset(p, step),
      step: step,
      pageCount: 105,
    );
    if (idx != p) {
      throw StateError('FAIL: 回环 page=$p 得到 $idx');
    }
    _passed++;
  }

  // ⑤ 页码钳制（渲染层 goToPage 用）
  check(clampPage(5, 3) == 2, 'clamp：上界');
  check(clampPage(-1, 3) == 0, 'clamp：下界');
  check(clampPage(0, 0) == 0, 'clamp：页数未知时回 0');
  check(clampPage(3, 1) == 0, 'clamp：占位 1 页时只允许 0');

  // ⑥ 是否需要落位（决定 isReady 何时放行）
  check(needsPositioning() == false, '落位：无目标');
  check(needsPositioning(targetPage: 0) == false, '落位：第 0 页不算');
  check(needsPositioning(targetPage: 1) == true, '落位：指定页');
  check(needsPositioning(targetPage: -1) == true, '落位：上一章末页');
  check(needsPositioning(anchor: 'top') == false, '落位：锚点 top 不算');
  check(needsPositioning(anchor: '') == false, '落位：空锚点不算');
  check(needsPositioning(anchor: 'n1') == true, '落位：章节锚点');
  check(needsPositioning(restoreRatio: 0.0) == true, '落位：比例为 0 也算');
  check(needsPositioning(restoreRatio: 0.5) == true, '落位：比例');

  // ignore: avoid_print
  print('verify_renderer_logic: $_passed 项通过');
}
