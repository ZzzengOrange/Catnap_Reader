/// 阅读进度的纯计算。
library;

/// 章内位置比例（0..1），存进 `Book.chapterScrollPosition`。
double calculateChapterScrollRatio({
  required int pageIndex,
  required int pageCount,
}) {
  if (pageCount <= 0) return 0;
  final index = pageIndex.clamp(0, pageCount - 1);
  return (index / pageCount).clamp(0.0, 1.0);
}

/// 全书阅读进度（0..1），用于书架上的进度环。
double calculateReadingProgress({
  required int chapterIndex,
  required int chapterCount,
  required int pageIndex,
  required int pageCount,
}) {
  if (chapterCount <= 0) return 0;

  final chapter = chapterIndex.clamp(0, chapterCount - 1);
  final delta = 1.0 / chapterCount;
  var progress = (chapter + 1) / chapterCount;

  if (pageCount > 0) {
    final page = pageIndex.clamp(0, pageCount - 1);
    progress -= delta;
    progress += delta * ((page + 1) / pageCount);
  }

  return progress.clamp(0.0, 1.0);
}
