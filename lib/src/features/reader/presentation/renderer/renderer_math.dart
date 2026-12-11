import 'dart:math' as math;

/// 分页几何的**纯函数**（零 Flutter / 零 WebView 依赖）。
///
/// 这些公式与 `lib/src/web/reader_script.dart` 里的 JS 实现一一对应：
/// `pageStep` / `calculatePageCount`（bySpan 与 byScroll 互校）/
/// `calculateScrollOffset` / `calculateCurrentPageIndex`。
///
/// 存在的理由有三个：
/// 1. `flutter test` 在本机不可用，而本文件是纯 Dart，可用 `dart run tool/verify_renderer_logic.dart` 直接验证；
/// 2. Dart 侧（分页兜底、页码钳制）与 JS 侧必须用同一套公式，否则「UI 说第 N 页、页面在第 N-1 页」；
/// 3. Stage 2 的 `FrameRenderer` 直接复用这里，不再复制一份。
///
/// 约定：所有入参单位都是 CSS px（与 WebView 视口一致），列间距 `columnGap` 当前恒为 0。

/// 一页的滚动步长 = 一屏尺寸 + 列间距。
double pageStep({required double safeSize, int columnGap = 0}) =>
    safeSize + columnGap;

/// ① 按内容跨度算页数（对应 JS `bySpan`）。
int pageCountBySpan({
  required double span,
  required double step,
  int columnGap = 0,
}) {
  if (span <= 0 || step <= 0) return 1;
  return ((span + columnGap) / step).round();
}

/// ① 按最大可滚动距离算页数（对应 JS `byScroll`）。
int pageCountByScroll({required double maxScroll, required double step}) {
  if (step <= 0) return 1;
  return (math.max(0.0, maxScroll) / step).floor() + 1;
}

/// 两种算法互校后的最终页数（对应 JS `Math.max(1, Math.min(bySpan, byScroll + 1))`）。
///
/// 互校的意义：`scrollWidth` 受浮点列宽影响可能多出几像素，
/// `byScroll` 受最后一页是否可滚影响可能少 1 —— 取两者夹逼后的值最稳。
int resolvePageCount({required int bySpan, required int byScroll}) =>
    math.max(1, math.min(bySpan, byScroll + 1));

/// ② 页码 → 滚动偏移（对应 JS `calculateScrollOffset`）。
double pageOffset(int page, double step) => page * step;

/// ③ 滚动偏移 → 页码，并夹回 `[0, pageCount - 1]`
/// （对应 JS `calculateCurrentPageIndex`，含「窄屏四舍五入多出一页」的夹取）。
int pageIndexFromScroll({
  required double scroll,
  required double step,
  required int pageCount,
  int columnGap = 0,
}) {
  if (step <= 0) return 0;
  final raw = ((scroll + columnGap) / step).round();
  return raw.clamp(0, math.max(0, pageCount - 1));
}

/// 页码钳制：`totalPages` 还没上报（占位 1 或 0）时一律回 0。
int clampPage(int page, int totalPages) {
  if (totalPages <= 0) return 0;
  return page.clamp(0, totalPages - 1);
}

/// 本次进章是否需要「落位」—— 决定 `isReady` 何时放行。
///
/// - `targetPage == 0` 不算落位（章首是默认位置，不需要额外锚定）
/// - `targetPage == -1` 表示「上一章最后一页」，算落位
bool needsPositioning({
  int? targetPage,
  String? anchor,
  double? restoreRatio,
}) {
  if (targetPage != null && targetPage != 0) return true;
  if (restoreRatio != null) return true;
  return anchor != null && anchor.isNotEmpty && anchor != 'top';
}
