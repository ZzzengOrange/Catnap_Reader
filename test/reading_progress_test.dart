import 'package:catnap/src/features/library/domain/reading_progress.dart';
import 'package:flutter_test/flutter_test.dart';

/// 进度公式的回归测试。
void main() {
  group('calculateChapterScrollRatio', () {
    test('第 0 页是 0，最后一页是 (N-1)/N', () {
      expect(calculateChapterScrollRatio(pageIndex: 0, pageCount: 12), 0.0);
      expect(
        calculateChapterScrollRatio(pageIndex: 11, pageCount: 12),
        closeTo(11 / 12, 1e-9),
      );
    });

    test('越界页号会被夹到 0..N-1', () {
      expect(
        calculateChapterScrollRatio(pageIndex: 99, pageCount: 12),
        closeTo(11 / 12, 1e-9),
      );
      expect(calculateChapterScrollRatio(pageIndex: -3, pageCount: 12), 0.0);
    });

    test('页数为 0 时返回 0，不除零', () {
      expect(calculateChapterScrollRatio(pageIndex: 3, pageCount: 0), 0.0);
    });
  });

  group('calculateReadingProgress', () {
    test('20 章、第 5 章第 3 页：全书 21.25%', () {
      // delta = 1/20 = 0.05 0.25 - 0.05 + 0.05 × 3/12 = 0.2125
      final progress = calculateReadingProgress(
        chapterIndex: 4,
        chapterCount: 20,
        pageIndex: 2,
        pageCount: 12,
      );

      expect(progress, closeTo(0.2125, 1e-9));
    });

    test('第一章第一页不是 0%，而是本章的 1/N', () {
      final progress = calculateReadingProgress(
        chapterIndex: 0,
        chapterCount: 20,
        pageIndex: 0,
        pageCount: 12,
      );

      expect(progress, closeTo(0.05 * (1 / 12), 1e-9));
    });

    test('最后一章最后一页是 100%', () {
      final progress = calculateReadingProgress(
        chapterIndex: 19,
        chapterCount: 20,
        pageIndex: 11,
        pageCount: 12,
      );

      expect(progress, 1.0);
    });

    test('章节数为 0 时返回 0', () {
      expect(
        calculateReadingProgress(
          chapterIndex: 0,
          chapterCount: 0,
          pageIndex: 0,
          pageCount: 1,
        ),
        0.0,
      );
    });

    test('页码越界不会把进度推到 1 之外', () {
      final progress = calculateReadingProgress(
        chapterIndex: 5,
        chapterCount: 10,
        pageIndex: 999,
        pageCount: 12,
      );

      expect(progress, lessThanOrEqualTo(1.0));
      expect(progress, greaterThan(0.0));
    });
  });
}
