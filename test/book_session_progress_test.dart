import 'package:catnap/src/features/library/data/epub_parser.dart';
import 'package:catnap/src/features/library/domain/book.dart';
import 'package:catnap/src/features/reader/data/book_session.dart';
import 'package:flutter_test/flutter_test.dart';

/// 进度公式 + 防抖 + flush 的回归测试。
class FakeStore {
  final List<({int chapter, double progress, double? scroll})> writes = [];

  Future<void> persist({
    required int bookId,
    required int currentChapterIndex,
    required double progress,
    required double? scrollPosition,
  }) async {
    writes.add((
      chapter: currentChapterIndex,
      progress: progress,
      scroll: scrollPosition,
    ));
  }
}

void main() {
  Book makeBook({
    int currentChapterIndex = 0,
    double? chapterScrollPosition = 0.0,
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    return Book()
      ..fileHash = 'HASH'
      ..title = '进度书'
      ..author = '作者'
      ..authors = ['作者']
      ..epubVersion = '3.0'
      ..totalChapters = 4
      ..currentChapterIndex = currentChapterIndex
      ..chapterScrollPosition = chapterScrollPosition
      ..createdAt = now
      ..updatedAt = now;
  }

  EpubMeta makeMeta({int chapters = 4}) {
    return EpubMeta(
      opfPath: 'OEBPS/content.opf',
      opfDir: 'OEBPS',
      title: '进度书',
      author: '作者',
      epubVersion: '3.0',
      manifest: const {},
      spine: [
        for (var i = 0; i < chapters; i++)
          SpineItem(
            index: i,
            href: 'OEBPS/c$i.xhtml',
            idref: 'c$i',
            mediaType: 'application/xhtml+xml',
            linear: true,
          ),
      ],
      direction: 0,
    );
  }

  /// 记录所有落库调用的假仓储。
  BookSession makeSession(Book book, FakeStore store, {int chapters = 4}) {
    return BookSession(
      book: book,
      meta: makeMeta(chapters: chapters),
      persistProgress: store.persist,
    );
  }

  group('computeProgress（N=4 / T=10 表格）', () {
    late BookSession session;

    setUp(() {
      session = makeSession(makeBook(), FakeStore());
    });

    void check({
      required int chapter,
      required int page,
      required double expected,
    }) {
      expect(
        session.computeProgress(
          chapterIndex: chapter,
          pageInChapter: page,
          totalPages: 10,
        ),
        closeTo(expected, 1e-9),
        reason: '第 $chapter 章第 $page 页',
      );
    }

    test('课程表格前五行', () {
      check(chapter: 0, page: 0, expected: 0.025);
      check(chapter: 0, page: 4, expected: 0.125);
      check(chapter: 0, page: 9, expected: 0.25);
      check(chapter: 1, page: 0, expected: 0.275);
      check(chapter: 2, page: 0, expected: 0.525);
    });

    test('最后一章最后一页 = 1.0', () {
      check(chapter: 3, page: 9, expected: 1.0);
    });

    test('边界：一章只有一页 = 整章读完', () {
      expect(
        session.computeProgress(
          chapterIndex: 0,
          pageInChapter: 0,
          totalPages: 1,
        ),
        0.25,
      );
      expect(
        session.computeProgress(
          chapterIndex: 3,
          pageInChapter: 0,
          totalPages: 10,
        ),
        closeTo(0.775, 1e-9),
      );
    });

    test('同一章内翻页，进度会动（这就是公式存在的理由）', () {
      final first = session.computeProgress(
        chapterIndex: 1,
        pageInChapter: 0,
        totalPages: 12,
      );
      final later = session.computeProgress(
        chapterIndex: 1,
        pageInChapter: 6,
        totalPages: 12,
      );
      expect(later, greaterThan(first));
    });

    test('totalPages = 0（JS 还没算完）退化成「整章读完」', () {
      expect(
        session.computeProgress(
          chapterIndex: 1,
          pageInChapter: 0,
          totalPages: 0,
        ),
        0.5,
      );
    });

    test('空书不崩，返回 0', () {
      final empty = BookSession(
        book: makeBook(),
        meta: makeMeta(chapters: 0),
        persistProgress: FakeStore().persist,
      );
      expect(
        empty.computeProgress(chapterIndex: 0, pageInChapter: 0, totalPages: 1),
        0.0,
      );
    });
  });

  group('computeScrollRatio', () {
    test('用 page / total，恢复端 round 能还原', () {
      final session = makeSession(makeBook(), FakeStore());
      expect(session.computeScrollRatio(pageInChapter: 0, totalPages: 10), 0.0);
      expect(session.computeScrollRatio(pageInChapter: 5, totalPages: 10), 0.5);
      expect(
        session.computeScrollRatio(pageInChapter: 9, totalPages: 10),
        closeTo(0.9, 1e-9),
      );
      expect(
        session.computeScrollRatio(pageInChapter: 0, totalPages: 0),
        isNull,
      );
    });
  });

  group('恢复值兜底', () {
    test('章节下标越界时回 0', () {
      expect(
        makeSession(
          makeBook(currentChapterIndex: 99),
          FakeStore(),
        ).initialChapterIndex,
        0,
      );
      expect(
        makeSession(
          makeBook(currentChapterIndex: -2),
          FakeStore(),
        ).initialChapterIndex,
        0,
      );
      expect(
        makeSession(
          makeBook(currentChapterIndex: 2),
          FakeStore(),
        ).initialChapterIndex,
        2,
      );
    });

    test('章内比例越界 / NaN 时当作「章首」', () {
      expect(
        makeSession(
          makeBook(chapterScrollPosition: 1.5),
          FakeStore(),
        ).initialScrollRatio,
        isNull,
      );
      expect(
        makeSession(
          makeBook(chapterScrollPosition: -0.1),
          FakeStore(),
        ).initialScrollRatio,
        isNull,
      );
      expect(
        makeSession(
          makeBook(chapterScrollPosition: null),
          FakeStore(),
        ).initialScrollRatio,
        isNull,
      );
      expect(
        makeSession(
          makeBook(chapterScrollPosition: 0.42),
          FakeStore(),
        ).initialScrollRatio,
        0.42,
      );
    });
  });

  group('saveProgress / flushProgress', () {
    test('连续请求只落库一次，写的是最后一次快照', () async {
      final store = FakeStore();
      final session = makeSession(makeBook(), store);

      for (var page = 0; page < 5; page++) {
        session.saveProgress(
          currentChapterIndex: 1,
          currentPageInChapter: page,
          totalPagesInChapter: 10,
        );
      }

      expect(store.writes, isEmpty, reason: '10ms 防抖期间不该写库');

      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(store.writes.length, 1, reason: '5 次请求应合并成 1 次');
      expect(store.writes.single.chapter, 1);
      expect(store.writes.single.progress, closeTo(0.375, 1e-9));
    });

    test('flushProgress 立刻落库，不等防抖', () async {
      final store = FakeStore();
      final session = makeSession(makeBook(), store);

      session.saveProgress(
        currentChapterIndex: 0,
        currentPageInChapter: 3,
        totalPagesInChapter: 10,
      );
      await session.flushProgress();

      expect(store.writes.length, 1);
      expect(store.writes.single.scroll, closeTo(0.3, 1e-9));
    });

    test('flush 后没有待写入内容，再 flush 不会重复写', () async {
      final store = FakeStore();
      final session = makeSession(makeBook(), store);

      session.saveProgress(
        currentChapterIndex: 0,
        currentPageInChapter: 1,
        totalPagesInChapter: 10,
      );
      await session.flushProgress();
      await session.flushProgress();

      expect(store.writes.length, 1);
    });

    test('★ dispose 会丢弃待写入（所以调用方必须先 flush）', () async {
      final store = FakeStore();
      final session = makeSession(makeBook(), store);

      session.saveProgress(
        currentChapterIndex: 3,
        currentPageInChapter: 9,
        totalPagesInChapter: 10,
      );
      session.dispose();

      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(store.writes, isEmpty);
    });

    test('落库回调抛异常不会冒成未捕获错误', () async {
      final session = BookSession(
        book: makeBook(),
        meta: makeMeta(),
        persistProgress:
            ({
              required int bookId,
              required int currentChapterIndex,
              required double progress,
              required double? scrollPosition,
            }) async {
              throw StateError('Isar 已关闭');
            },
      );

      session.saveProgress(
        currentChapterIndex: 0,
        currentPageInChapter: 0,
        totalPagesInChapter: 1,
      );

      await Future<void>.delayed(const Duration(milliseconds: 40));
    });
  });
}
