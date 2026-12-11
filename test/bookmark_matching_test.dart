import 'package:catnap/src/features/reader/domain/bookmark.dart';
import 'package:catnap/src/features/reader/domain/bookmark_matching.dart';
import 'package:flutter_test/flutter_test.dart';

Bookmark bookmark({
  int spineIndex = 3,
  String? anchorId,
  double ratio = 0.5,
  int createdAt = 1,
}) {
  return Bookmark.create(
    fileHash: 'hash_x',
    spineIndex: spineIndex,
    anchorId: anchorId,
    scrollRatio: ratio,
    createdAt: createdAt,
  );
}

void main() {
  group('findBookmarkNear：进度优先', () {
    test('同章、进度接近 → 命中（锚点不同也命中，证明锚点不参与判重）', () {
      final list = [bookmark(anchorId: 'chapter3', ratio: 0.50)];
      final found = findBookmarkNear(
        list,
        spineIndex: 3,
        scrollRatio: 0.505,
        totalPages: 100,
      );
      expect(found, isNotNull);
    });

    test('同章、同锚点但相隔 20 页 → 不命中（旧规则会误删的回归）', () {
      final list = [bookmark(anchorId: 'chapter3', ratio: 0.10)];
      final found = findBookmarkNear(
        list,
        spineIndex: 3,
        scrollRatio: 0.80,
        totalPages: 100,
      );
      expect(found, isNull, reason: '一章一个锚点的书，不能让整章只剩一个书签');
    });

    test('不同章节 → 不命中', () {
      final list = [bookmark(spineIndex: 2, ratio: 0.5)];
      final found = findBookmarkNear(
        list,
        spineIndex: 3,
        scrollRatio: 0.5,
        totalPages: 100,
      );
      expect(found, isNull);
    });

    test('单页章节（totalPages = 1，真实值）→ 整章算同一处', () {
      final list = [bookmark(ratio: 0.0)];
      expect(
        findBookmarkNear(list, spineIndex: 3, scrollRatio: 0.0, totalPages: 1),
        isNotNull,
      );
    });
  });

  group('findBookmarkNear：半页容差', () {
    test('200 页章节：相邻页（1/200）算不同位置', () {
      final list = [bookmark(ratio: 0.500)];
      expect(
        findBookmarkNear(
          list,
          spineIndex: 3,
          scrollRatio: 0.505,
          totalPages: 200,
        ),
        isNull,
      );
    });

    test('200 页章节：同一页内的抖动（0.001）算同一位置', () {
      final list = [bookmark(ratio: 0.500)];
      expect(
        findBookmarkNear(
          list,
          spineIndex: 3,
          scrollRatio: 0.501,
          totalPages: 200,
        ),
        isNotNull,
      );
    });

    test('3 页的短章节：相邻页仍然算不同位置（2% 上限兜底）', () {
      final list = [bookmark(ratio: 1 / 3)];
      expect(
        findBookmarkNear(
          list,
          spineIndex: 3,
          scrollRatio: 2 / 3,
          totalPages: 3,
        ),
        isNull,
      );
    });
  });

  group('findBookmarkNear：导入模式', () {
    test('没有分页信息时退回固定 2%', () {
      final list = [bookmark(ratio: 0.50)];
      expect(
        findBookmarkNear(list, spineIndex: 3, scrollRatio: 0.515),
        isNotNull,
      );
      expect(findBookmarkNear(list, spineIndex: 3, scrollRatio: 0.60), isNull);
    });
  });
}
