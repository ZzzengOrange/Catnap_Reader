import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../../../../web/reader_api.dart';

/// 渲染层对外暴露的只读状态。
///
/// 对应改造前散落在 `_ReaderScreenState` 里的三元组 + 三个布尔：
/// `currentPageInChapter / totalPagesInChapter / currentSpineItemIndex`
/// 与 `_loading / _switching / isPaginationReady`。
/// 收敛成一个不可变值对象后，UI 只监听它，不再关心底下是单文档还是三帧。
@immutable
class ReaderRenderState {
  /// 当前章节在 full spine 里的下标。
  final int chapterIndex;

  /// 章内当前页（0-based）。
  final int currentPage;

  /// 章内总页数。分页未就绪时为 1（占位）。
  final int totalPages;

  /// 页面已加载 **且** 页数已上报。对应旧代码的 `isPaginationReady`。
  final bool isReady;

  /// 正在切换章节。
  final bool isSwitching;

  /// 非空表示渲染层已降级（例如分页几何不可用，退回纵向滚动）。
  /// UI 可用它提示用户，但**不得**因此关闭翻页入口。
  final String? degradedReason;

  const ReaderRenderState({
    this.chapterIndex = 0,
    this.currentPage = 0,
    this.totalPages = 1,
    this.isReady = false,
    this.isSwitching = false,
    this.degradedReason,
  });

  /// 打开书籍、尚未拿到任何章时的初值。
  static const ReaderRenderState initial = ReaderRenderState();

  bool get hasChapter => chapterIndex >= 0;

  /// 派生出新状态。
  ///
  /// ⚠️ `null` 表示「保持原值」，**不能**用它来清除 [degradedReason]；
  /// 需要擦掉降级标记时，直接构造 [ReaderRenderState]（见 `SingleDocumentRenderer._emit`）。
  ReaderRenderState copyWith({
    int? chapterIndex,
    int? currentPage,
    int? totalPages,
    bool? isReady,
    bool? isSwitching,
    String? degradedReason,
  }) {
    return ReaderRenderState(
      chapterIndex: chapterIndex ?? this.chapterIndex,
      currentPage: currentPage ?? this.currentPage,
      totalPages: totalPages ?? this.totalPages,
      isReady: isReady ?? this.isReady,
      isSwitching: isSwitching ?? this.isSwitching,
      degradedReason: degradedReason ?? this.degradedReason,
    );
  }

  @override
  String toString() =>
      'ReaderRenderState(ch=$chapterIndex, page=$currentPage/$totalPages, '
      'ready=$isReady, switching=$isSwitching, degraded=$degradedReason)';

  /// 需要值相等语义：`copyWith` 每次都新建对象，[ValueNotifier] 靠 `==` 去重，
  /// 没有这个重载会让每一帧都触发一次监听方重建。
  @override
  bool operator ==(Object other) =>
      other is ReaderRenderState &&
      other.chapterIndex == chapterIndex &&
      other.currentPage == currentPage &&
      other.totalPages == totalPages &&
      other.isReady == isReady &&
      other.isSwitching == isSwitching &&
      other.degradedReason == degradedReason;

  @override
  int get hashCode => Object.hash(
    chapterIndex,
    currentPage,
    totalPages,
    isReady,
    isSwitching,
    degradedReason,
  );
}

/// 视口尺寸（已扣除页边距），由 UI 层的 LayoutBuilder 算出后下发。
///
/// 注意：这是**期望值**。iframe 渲染层会用文档实测值校准后再回写
/// `--reader-safe-width`，因为实测宽度与外部推算值可能差几像素
/// （Stage 0 探针实测 353 vs 推算 360）。
@immutable
class ReaderLayout {
  final double safeWidth;
  final double safeHeight;
  final double padTop;
  final double padLeft;

  const ReaderLayout({
    required this.safeWidth,
    required this.safeHeight,
    this.padTop = 0,
    this.padLeft = 0,
  });

  bool get isValid => safeWidth > 0 && safeHeight > 0;

  ReaderLayout copyWith({
    double? safeWidth,
    double? safeHeight,
    double? padTop,
    double? padLeft,
  }) {
    return ReaderLayout(
      safeWidth: safeWidth ?? this.safeWidth,
      safeHeight: safeHeight ?? this.safeHeight,
      padTop: padTop ?? this.padTop,
      padLeft: padLeft ?? this.padLeft,
    );
  }

  @override
  String toString() =>
      'ReaderLayout($safeWidth x $safeHeight, pad=$padTop/$padLeft)';
}

/// 打开某一章时的定位意图。
@immutable
class ChapterTarget {
  final int chapterIndex;

  /// 章内锚点；`top` 表示章首。
  final String anchor;

  /// 目标页：
  /// - `null` / `0` → 首页
  /// - `> 0` → 指定页
  /// - `-1` → 上一章最后一页（此时由渲染层在拿到页数后自行换算）
  final int? targetPage;

  /// 章内百分比（书签无锚点时使用）。
  final double? restoreRatio;

  const ChapterTarget({
    required this.chapterIndex,
    this.anchor = 'top',
    this.targetPage,
    this.restoreRatio,
  });

  @override
  String toString() =>
      'ChapterTarget(#$chapterIndex, anchor=$anchor, '
      'page=$targetPage, ratio=$restoreRatio)';
}

/// 渲染层 → UI 的上行事件集合。
///
/// 对应旧代码里注册在 `InAppWebViewController` 上的 8 个 `addJavaScriptHandler`。
/// 抽成回调对象后，UI 不再直接接触 WebView。
class ReaderRendererCallbacks {
  /// 页数或当前页变化。
  final void Function(int currentPage, int totalPages) onPaginationChanged;

  /// 当前视口命中的目录锚点。
  final void Function(List<String> anchorIds) onScrollAnchors;

  /// 点击空白区域（用于左右 30% 翻页 / 中间呼出工具栏）。
  final void Function(double x, double y) onTap;

  /// 点击链接。
  final void Function(String href, double x, double y) onLinkTap;

  /// 点击脚注。
  final void Function(
    String html,
    double left,
    double top,
    double width,
    double height,
    String baseUrl,
  )
  onFootnoteTap;

  /// 长按图片。
  final void Function(String src, double x, double y, double width, double height)
  onImageLongPress;

  /// 横滑（velocity 单位 px/s，负值 = 向左甩）。
  final void Function(double velocity) onSwipe;

  /// 视口尺寸变化（转屏 / 分屏 / 折叠屏）。
  final void Function() onViewportResize;

  const ReaderRendererCallbacks({
    required this.onPaginationChanged,
    required this.onScrollAnchors,
    required this.onTap,
    required this.onLinkTap,
    required this.onFootnoteTap,
    required this.onImageLongPress,
    required this.onSwipe,
    required this.onViewportResize,
  });
}

/// 阅读器渲染层的统一契约。
///
/// 两个实现：
/// - [SingleDocumentRenderer]：单 WebView + 每章 `loadData`（改造前的行为，回退用）
/// - `FrameRenderer`：固定骨架 + 三 iframe（Stage 2 起）
///
/// 约束：**接口不暴露任何 WebView 类型**，这样 UI 层可以完全不知道底层形态。
abstract class ReaderRenderer {
  /// 只读状态。UI 通过 [ValueListenableBuilder] 订阅。
  ValueListenable<ReaderRenderState> get state;

  /// 渲染层自有的显示组件。
  ///
  /// UI 直接把它塞进布局即可，**不需要**知道底下是 WebView 还是 iframe 组壳。
  /// 这是契约里唯一返回 Widget 的成员：仍然没有暴露任何 WebView 类型。
  Widget buildView();

  /// 打开某章，并按 [ChapterTarget] 定位。
  Future<void> openChapter(ChapterTarget target);

  /// 章内翻页（0-based）。
  Future<void> goToPage(int page);

  /// 下发视口尺寸。实现方需自行判断变化并触发重排。
  Future<void> updateLayout(ReaderLayout layout);

  /// 下发主题与排版参数（字号、行高、字体等）。
  Future<void> updateTheme(ReaderThemePayload theme);

  /// 下发当前章需要监视的目录锚点。
  Future<void> setAnchors(List<String> anchors);

  /// 按章内百分比恢复位置（0.0 ~ 1.0）。
  Future<void> restoreScrollRatio(double ratio);

  /// 取锚点附近的正文片段（书签摘要用）。无内容返回 null。
  Future<String?> extractExcerptAtAnchor(String anchor);

  /// 命中测试：给定坐标是否落在非文字元素上（链接/图片），
  /// 用于决定点击是翻页还是交给内容处理。
  Future<bool> hitTestNonText(double x, double y);

  /// 释放资源（WebView 控制器、桥、缓存）。
  /// 系统内存压力：释放可再生的资源（非当前帧、图片缓存），不改变阅读位置。
  void releaseMemory(String reason);

  Future<void> dispose();
}
