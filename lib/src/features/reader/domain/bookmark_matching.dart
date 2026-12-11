import 'dart:math' as math;

import 'bookmark.dart';

/// 在给定的书签集合里找"和这个位置是同一条"的书签。
///
/// 同章内只按章内进度判重，锚点不参与；容差为半页（最多 2%）。
Bookmark? findBookmarkNear(
  Iterable<Bookmark> bookmarks, {
  required int spineIndex,
  required double scrollRatio,
  int? totalPages,
  double importTolerance = 0.02,
}) {
  final tolerance = totalPages == null
      ? importTolerance
      : math.min(importTolerance, 0.6 / totalPages);

  for (final b in bookmarks) {
    if (b.spineIndex != spineIndex) continue;
    if ((b.scrollRatio - scrollRatio).abs() <= tolerance) return b;
  }
  return null;
}
