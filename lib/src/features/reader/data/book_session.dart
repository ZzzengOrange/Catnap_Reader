// 一次「打开书」的会话状态：书 + spine + 目录树 + 各种查询索引。
// spineIndex 使用 full spine 下标；linear=false 的项单独存放。

import 'dart:async';
import 'dart:developer' as developer;

import '../../library/data/epub_parser.dart';
import '../../library/domain/book.dart';
import '../../library/domain/epub_toc.dart';
import '../../library/domain/reading_progress.dart';
import 'epub_url.dart';

/// 把进度写回数据库的回调。
typedef PersistProgress =
    Future<void> Function({
      required int bookId,
      required int currentChapterIndex,
      required double progress,
      required double? scrollPosition,
    });

/// 一次阅读会话。
class BookSession {
  /// 书架里的书（含 fileHash / title / currentChapterIndex…）
  final Book book;

  /// EPUB 骨架（spine / manifest / toc）
  final EpubMeta meta;

  /// 进度落库回调（由阅读器注入，见 [PersistProgress]）。
  final PersistProgress persistProgress;

  BookSession({
    required this.book,
    required this.meta,
    required this.persistProgress,
  }) {
    _spine.addAll(meta.spine);
    _noLinearSpine.addAll(meta.spine.where((item) => !item.linear));
    _manifestToc = meta.toc;
    _buildTocLookupMaps();
  }

  final List<SpineItem> _spine = [];

  /// `linear="no"` 的项单独放（封面、版权页、脚注页……）
  final List<SpineItem> _noLinearSpine = [];

  List<TocItem> _manifestToc = const <TocItem>[];

  // 预计算的索引（一次构建，查询 O(1)） ────────────────────────── DFS 摊平的目录（含纯分组节点，保证下标 == TocItem.id）。
  final List<TocItem> _flatToc = [];

  /// (path, anchor) → 在 _flatToc 里的下标。
  final Map<Href, int> _hrefToTocIndexMap = {};

  /// spine 文件路径 → 该文件里所有目录锚点（按目录顺序）。
  final Map<String, List<String>> _spineToAnchorsMap = {};

  /// spine 文件路径 → 指向该文件**章首**的目录下标（无 fragment 的目录项）。
  /// 用于兜底标题：目录项没有 fragment 时，它就是这一章的标题。
  final Map<String, int> _spineToTocIndex = {};

  /// spine 下标 → 兜底高亮的目录项（「最近一个已越过的目录项」）。
  final List<TocItem> _tocItemFallback = [];

  /// WebView 上报的「当前屏幕上可见的锚点」。
  Set<String> _activeAnchors = {};

  // 进度保存的防抖状态 ──────────────────────────────── 防抖计时器。10ms 的取值理由见 [saveProgress]。
  Timer? _debounceTimer;

  /// 最近一次「待写入」的进度。
  _PendingProgress? _pending;

  // Getter
  Book get shelfBook => book;
  List<SpineItem> get spine => _spine;
  List<SpineItem> get noLinearSpine => _noLinearSpine;
  List<TocItem> get toc => _manifestToc;
  Set<String> get activeAnchors => _activeAnchors;

  /// 构造完成即已加载。
  bool get isLoaded => _spine.isNotEmpty;

  String get fileHash => book.fileHash;

  // 索引

  /// 预计算所有目录相关的查询索引。
  void _buildTocLookupMaps() {
    _flatToc.clear();
    _hrefToTocIndexMap.clear();
    _spineToAnchorsMap.clear();
    _spineToTocIndex.clear();

    // 1) DFS 遍历目录树，边遍历边建两张表
    void processItem(TocItem item) {
      // id 在解析阶段已按 DFS 分配；
      item.id = _flatToc.length;
      _flatToc.add(item);

      // ① (path, anchor) → 下标。
      if (!item.href.isEmpty) {
        _hrefToTocIndexMap[item.href] = item.id;

        // 指向文件本身（anchor 为 top）的目录项，就是这一章的章首标题。
        if (item.href.anchor == 'top') {
          _spineToTocIndex.putIfAbsent(item.href.path, () => item.id);
        }

        // ② spine 文件路径 → 该文件里出现过的所有锚点（去重）。
        final anchors = _spineToAnchorsMap.putIfAbsent(
          item.href.path,
          () => <String>[],
        );
        if (!anchors.contains(item.href.anchor)) {
          anchors.add(item.href.anchor);
        }
      }

      for (final child in item.children) {
        processItem(child);
      }
    }

    for (final item in _manifestToc) {
      processItem(item);
    }

    // 2) 为每个 spine 项算一个「兜底高亮的目录项」 ────────────── 场景：用户在 chapter2.xhtml 里翻到第 5 页，但这一页没有跨过任何 目录锚点（可能这个文件根本没有锚点，或者 JS 还没上报）。这时高亮应该落在「最近一个已经被越过的目录项」上，而不是空白。算法：顺序扫 spine，维护一个「当前正在生效的目录项」游标 cursor；每一项先记下 cursor，再看这个文件是否有目录锚点 —— 有的话把 cursor 推进到「该文件最后一个锚点对应的目录项」。
    var cursor = TocItem(
      label: book.title, // 还没进第一章时，高亮显示书名
      href: Href.empty,
      id: -1,
    );
    _tocItemFallback.clear();
    for (final spineItem in _spine) {
      final anchors = _spineToAnchorsMap[spineItem.href] ?? const <String>[];

      // 先看这个文件自己有没有章首目录项：有就直接用它当标题。
      // 旧实现先记 cursor 再推进，导致无 fragment 的书整体串到上一章。
      final ownIndex = _spineToTocIndex[spineItem.href];
      if (ownIndex != null && ownIndex >= 0 && ownIndex < _flatToc.length) {
        cursor = _flatToc[ownIndex];
      }
      _tocItemFallback.add(cursor);

      if (anchors.isNotEmpty) {
        final lastHref = Href(spineItem.href, anchors.last);
        final tocIndex = _hrefToTocIndexMap[lastHref];
        if (tocIndex != null) {
          cursor = _flatToc[tocIndex];
        }
      }
    }
  }

  /// 取 spine 项的文件路径（用于校验高亮项是否属于当前章）。
  String? spineHrefAt(int index) =>
      index >= 0 && index < _spine.length ? _spine[index].href : null;

  /// 这个 spine 文件里应该被 JS 监视的所有锚点 id。
  List<String> getAnchorsForSpine(String spinePath) =>
      _spineToAnchorsMap[spinePath] ?? const <String>[];

  // 查询：目录项 → spine 下标

  /// 目录项 → full spine 下标。
  int? findSpineIndexForTocItem(TocItem item) {
    // 关键一步：父节点不链接时，向下找第一个有链接的后代。
    final target = item.firstNavigable();
    if (target == null) return null;

    // 只比 path，不比 anchor —— spine 项只记文件，章内位置是另一个维度（anchor）。
    final index = _spine.indexWhere((s) => s.href == target.href.path);
    return index == -1 ? null : index;
  }

  /// WebView 里的 URL → full spine 下标。
  int? findSpineIndexByUrl(String url) {
    String path;

    if (url.startsWith('${EpubUrl.scheme}://')) {
      // 规则全部交给 EpubUrl：别的书的链接、段数不对，一律返回 null。
      final resolved = EpubUrl.relativePathFromBookUrl(url, fileHash);
      if (resolved == null) return null;
      path = resolved;
    } else {
      // 相对路径：砍掉 #锚点 / ?query，并做 URL 解码
      final raw = url.split('#').first.split('?').first;
      try {
        path = Uri.decodeFull(raw);
      } on ArgumentError {
        path = raw;
      }
    }

    final index = _spine.indexWhere((s) => s.href == path);
    return index == -1 ? null : index;
  }

  /// 拼出交给 WebView 的 URL（导航语义：锚点缺省补 `top`）。
  String getSpineItemUrl(int index, [String anchor = 'top']) {
    if (index < 0 || index >= _spine.length) return '';
    return EpubUrl.chapterUrl(fileHash, _spine[index].href, anchor: anchor);
  }

  // 高亮：可见锚点 → 目录项

  /// 更新 JS 上报的可见锚点。
  void updateActiveAnchors(List<String> anchorIds) {
    _activeAnchors = anchorIds.toSet();
  }

  /// 把「当前章 + 可见锚点」拼成一组 (path, anchor) 键。
  Set<Href> generateActivatedHrefKeys(int currentSpineItemIndex) {
    if (currentSpineItemIndex < 0 || currentSpineItemIndex >= _spine.length) {
      return <Href>{};
    }
    final path = _spine[currentSpineItemIndex].href;
    return _activeAnchors.map((anchor) => Href(path, anchor)).toSet();
  }

  /// 当前该高亮的目录项。
  Set<TocItem> resolveActiveItems(int currentSpineItemIndex) {
    final activeItems = <TocItem>{};

    for (final href in generateActivatedHrefKeys(currentSpineItemIndex)) {
      final tocIndex = _hrefToTocIndexMap[href];
      if (tocIndex != null && tocIndex >= 0 && tocIndex < _flatToc.length) {
        activeItems.add(_flatToc[tocIndex]);
      }
    }

    // 兜底：这个文件没有任何可见锚点（可能压根没锚点），用「最近一个已越过的目录项」。
    if (activeItems.isEmpty &&
        currentSpineItemIndex < _tocItemFallback.length) {
      activeItems.add(_tocItemFallback[currentSpineItemIndex]);
    }

    return activeItems;
  }

  /// 恢复用：上次读到第几章。
  int get initialChapterIndex {
    final raw = book.currentChapterIndex;
    if (raw < 0 || raw >= _spine.length) return 0;
    return raw;
  }

  /// 恢复用：章内位置比例。
  double? get initialScrollRatio {
    final raw = book.chapterScrollPosition;
    if (raw == null) return null;
    if (raw.isNaN || raw.isInfinite || raw < 0 || raw > 1) return null;
    return raw;
  }

  /// 计算全书百分比（0..1）。
  double computeProgress({
    required int chapterIndex,
    required int pageInChapter,
    required int totalPages,
  }) {
    return calculateReadingProgress(
      chapterIndex: chapterIndex,
      chapterCount: _spine.length,
      pageIndex: pageInChapter,
      pageCount: totalPages,
    );
  }

  /// 章内位置比例（存进 `chapterScrollPosition`）。
  double? computeScrollRatio({
    required int pageInChapter,
    required int totalPages,
  }) {
    if (totalPages <= 0) return null;
    return calculateChapterScrollRatio(
      pageIndex: pageInChapter,
      pageCount: totalPages,
    );
  }

  /// 请求保存进度（防抖）。
  void saveProgress({
    required int currentChapterIndex,
    required int currentPageInChapter,
    required int totalPagesInChapter,
  }) {
    if (_spine.isEmpty) return;

    // 记下最新值（覆盖旧的，天然实现「只保留最后一次」）
    _pending = _PendingProgress(
      chapterIndex: currentChapterIndex,
      pageInChapter: currentPageInChapter,
      totalPages: totalPagesInChapter,
    );

    _debounceTimer?.cancel();
    _debounceTimer = Timer(
      const Duration(milliseconds: 10),
      () => unawaited(_writePending()),
    );
  }

  /// 真正落库。
  Future<void> _writePending() async {
    final pending = _pending;
    _pending = null;
    if (pending == null) return;

    try {
      await persistProgress(
        bookId: book.id,
        currentChapterIndex: pending.chapterIndex,
        progress: computeProgress(
          chapterIndex: pending.chapterIndex,
          pageInChapter: pending.pageInChapter,
          totalPages: pending.totalPages,
        ),
        scrollPosition: computeScrollRatio(
          pageInChapter: pending.pageInChapter,
          totalPages: pending.totalPages,
        ),
      );
    } catch (e) {
      // 进度写失败不该打断阅读（比如页面正在退出、Isar 已关闭）。
      developer.log('保存阅读进度失败（已忽略）：$e', name: 'BookSession');
    }
  }

  /// 立刻把待写入的进度落库（不等防抖计时）。
  Future<void> flushProgress() async {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    await _writePending();
  }

  /// 释放资源。
  void dispose() {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    // 明确丢弃：避免「以为它还会被写进去」的错觉。
    _pending = null;
  }
}

/// 一次「待落库」的进度快照。
class _PendingProgress {
  final int chapterIndex;
  final int pageInChapter;
  final int totalPages;

  const _PendingProgress({
    required this.chapterIndex,
    required this.pageInChapter,
    required this.totalPages,
  });
}
