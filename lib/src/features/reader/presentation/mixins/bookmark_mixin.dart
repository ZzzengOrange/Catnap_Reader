part of '../reader_screen.dart';

/// 书签的"位置计算 + 加/删 + 跳回"。
mixin _BookmarkMixin on ConsumerState<ReaderScreen> {
  // 从 _ReaderScreenState 借来的状态
  /// 渲染层（可能还没建好：加载中/出错时为空）。
  ReaderRenderer? get renderer;

  BookSession? get bookmarkSession;

  int get currentSpineItemIndex;

  int get currentPageInChapter;

  int get totalPagesInChapter;

  /// 当前高亮的目录项（State 里已经算好，拿来当章节标题，避免在 build 里再遍历一次目录树）。
  Set<TocItem> get bookmarkActiveTocItems;

  /// 分页是否已经就绪（页面 loadStop + 真实页数已上报）。
  bool get isPaginationReady;

  /// 跳到指定章节（State 里的 `_goToChapter`）。
  Future<void> openChapterAt(
    int index, {
    String anchor = 'top',
    double? restoreRatio,
  });

  void saveProgressDebounced();

  // 位置

  /// 组装"当前阅读位置"。
  ReadingPosition currentReadingPosition() {
    // ① 章内进度
    double ratio = 0.0;
    if (totalPagesInChapter > 0) {
      // 页码 0 基、总页数 N：第 0 页 ≈ 0%，最后一页 ≈ (N-1)/N。
      ratio = currentPageInChapter / totalPagesInChapter;
    }

    // ② 锚点：跳过 'top'（虚拟锚点，语义等于"章首"，存下来没意义）
    String? anchor;
    final anchors = bookmarkSession?.activeAnchors ?? const <String>{};
    for (final a in anchors) {
      if (a != 'top') {
        anchor = a;
        break;
      }
    }

    // ③ 章节标题：优先用"当前高亮项"，但它必须属于当前文件。
    // 否则（无锚点的书、或 JS 还没上报）会沿用上一章的高亮项，出现"章名串一章"。
    String? title;
    final currentHref = bookmarkSession?.spineHrefAt(currentSpineItemIndex);
    if (bookmarkActiveTocItems.isNotEmpty) {
      final first = bookmarkActiveTocItems.first;
      final sameFile =
          currentHref == null ||
          first.href.isEmpty ||
          first.href.path == currentHref;
      if (sameFile) title = first.label;
    }
    title ??= () {
      final items = bookmarkSession?.resolveActiveItems(currentSpineItemIndex);
      return items != null && items.isNotEmpty ? items.first.label : null;
    }();

    return ReadingPosition(
      spineIndex: currentSpineItemIndex,
      anchorId: anchor,
      scrollRatio: ratio.clamp(0.0, 1.0),
      chapterTitle: title,
    );
  }

  /// 在已加载的书签列表里，找"当前这一处"对应的那一条。
  Bookmark? bookmarkNearCurrentPosition(List<Bookmark> bookmarks) {
    if (!isPaginationReady) return null;
    final pos = currentReadingPosition();
    return findBookmarkNear(
      bookmarks,
      spineIndex: pos.spineIndex,
      scrollRatio: pos.scrollRatio,
      totalPages: totalPagesInChapter,
    );
  }

  // 加 / 删

  /// 工具栏按钮的入口：有就取消，没有就加。
  Future<void> toggleBookmarkAtCurrentPosition(Bookmark? existing) async {
    if (!mounted) return;

    // 页数还没报上来时比例是占位值，加了也定位不准 —— 直接拒绝
    if (!isPaginationReady) {
      ToastService.showInfo('页面还在加载，稍后再加书签');
      return;
    }

    final notifier = ref.read(bookmarkListProvider(widget.fileHash).notifier);

    if (existing != null) {
      await notifier.removeBookmark(existing.id);
      if (!mounted) return;
      ToastService.showInfo('已取消书签');
      return;
    }

    final pos = currentReadingPosition();
    final excerpt = pos.anchorId == null
        ? null
        : await renderer?.extractExcerptAtAnchor(pos.anchorId!);
    if (!mounted) return;

    final added = await notifier.addBookmark(
      spineIndex: pos.spineIndex,
      anchorId: pos.anchorId,
      scrollRatio: pos.scrollRatio,
      // 和 UI 的已加/未加状态用同一个"半页"容差
      totalPages: totalPagesInChapter,
      excerpt: excerpt,
      chapterTitle: pos.chapterTitle,
    );
    if (!mounted) return;

    ToastService.showInfo(added ? '已加书签' : '这个位置已经有书签了');
  }

  // 跳回

  /// 跳到某条书签。
  Future<void> jumpToBookmark(Bookmark bookmark) async {
    if (bookmark.spineIndex == currentSpineItemIndex) {
      await renderer?.restoreScrollRatio(bookmark.scrollRatio);
      saveProgressDebounced();
      return;
    }

    await openChapterAt(
      bookmark.spineIndex,
      restoreRatio: bookmark.scrollRatio,
    );
  }
}
