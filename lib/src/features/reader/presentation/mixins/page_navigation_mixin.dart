part of '../reader_screen.dart';

/// 页码状态 + 翻页动作 + 边界判断。
mixin _PageNavigationMixin on ConsumerState<ReaderScreen> {
  // ═══ 从 _ReaderScreenState 借来的状态 ═══
  int get currentPageInChapter;
  set currentPageInChapter(int value);

  int get totalPagesInChapter;
  set totalPagesInChapter(int value);

  int get currentSpineItemIndex;

  List<SpineItem> get spineItems;

  /// 渲染层（可能还没建好：加载中/出错时为空）。
  ReaderRenderer? get renderer;

  /// 后面还有可读章节吗（跳过 linear == false 的脚注页）
  bool get canGoNextChapter;

  /// 前面还有可读章节吗
  bool get canGoPreviousChapter;

  /// 当前章节的真实页数是否已经报上来了。
  bool get isPaginationReady;

  // ═══ 跨职责依赖（由 _ReaderScreenState 实现） ═══
  Future<void> nextSpineItem();

  Future<void> previousSpineItem();

  void saveProgressDebounced();

  void showToast(String message);

  bool canPerformPageTurn(bool isNext) {
    // 页数还没到：静默忽略，别把占位值 1 当成真实页数
    if (!isPaginationReady) return false;

    if (isNext) {
      final atLastPage = currentPageInChapter >= totalPagesInChapter - 1;
      if (atLastPage && !canGoNextChapter) {
        showToast('已经是全书最后一页了');
        return false;
      }
    } else {
      final atFirstPage = currentPageInChapter <= 0;
      if (atFirstPage && !canGoPreviousChapter) {
        showToast('已经是全书第一页了');
        return false;
      }
    }
    return true;
  }

  /// 翻页入口：先判边界，再决定下一页 / 上一页。
  Future<void> handlePageTurn(bool isNext) async {
    if (!canPerformPageTurn(isNext)) return;
    if (isNext) {
      await nextPage();
    } else {
      await previousPage();
    }
  }

  Future<void> goToPage(int pageIndex) async {
    if (pageIndex < 0 || pageIndex >= totalPagesInChapter) return;

    // 页码的唯一写者是渲染层：它 jumpToPage 之后会回报 onPageChanged。
    // 这里再乐观地写一遍，会出现「UI 以为到了第 N 页、页面还停在第 N-1 页」的错位，
    // 而且会让进度存成一个渲染层并不在的页码。
    final target = renderer;
    if (target == null) return;
    await target.goToPage(pageIndex);
    saveProgressDebounced();
  }

  /// 下一页：章内优先，到边界才跨章。
  Future<void> nextPage() async {
    if (currentPageInChapter < totalPagesInChapter - 1) {
      await goToPage(currentPageInChapter + 1);
    } else {
      await nextSpineItem();
    }
    saveProgressDebounced();
  }

  /// 上一页。
  Future<void> previousPage() async {
    if (currentPageInChapter > 0) {
      await goToPage(currentPageInChapter - 1);
    } else {
      await previousSpineItem();
    }
    saveProgressDebounced();
  }
}
