import 'package:catnap/src/features/library/data/epub_parser.dart';
import 'package:catnap/src/features/library/domain/book.dart';
import 'package:catnap/src/features/library/domain/epub_toc.dart';
import 'package:catnap/src/features/reader/data/book_session.dart';
import 'package:flutter_test/flutter_test.dart';

/// BookSession 的索引 / 查询 / 高亮回归测试。
void main() {
  Book makeBook() {
    final now = DateTime.now().millisecondsSinceEpoch;
    return Book()
      ..fileHash = 'HASH'
      ..title = '目录书'
      ..author = '作者'
      ..authors = ['作者']
      ..epubVersion = '3.0'
      ..totalChapters = 2
      ..createdAt = now
      ..updatedAt = now;
  }

  SpineItem spineItem(int index, String path, {bool linear = true}) {
    return SpineItem(
      index: index,
      href: path,
      idref: 'c$index',
      mediaType: 'application/xhtml+xml',
      linear: linear,
    );
  }

  late TocItem section11;
  late TocItem chapter1;
  late TocItem chapter2;
  late BookSession session;

  setUp(() {
    section11 = TocItem(
      label: '1.1 信息',
      href: Href('OEBPS/c1.xhtml', 's1'),
      depth: 1,
    );
    chapter1 = TocItem(
      label: '第 1 章',
      href: Href('OEBPS/c1.xhtml'),
      children: [section11],
    );
    chapter2 = TocItem(label: '第 2 章', href: Href('OEBPS/c2.xhtml'), depth: 0);

    final meta = EpubMeta(
      opfPath: 'OEBPS/content.opf',
      opfDir: 'OEBPS',
      title: '目录书',
      author: '作者',
      epubVersion: '3.0',
      manifest: const {'c1': 'OEBPS/c1.xhtml', 'c2': 'OEBPS/c2.xhtml'},
      spine: [spineItem(0, 'OEBPS/c1.xhtml'), spineItem(1, 'OEBPS/c2.xhtml')],
      toc: [chapter1, chapter2],
      direction: 0,
    );

    session = BookSession(
      book: makeBook(),
      meta: meta,
      // 索引类测试不关心进度，给一个不会被调用的落库回调。
      persistProgress:
          ({
            required int bookId,
            required int currentChapterIndex,
            required double progress,
            required double? scrollPosition,
          }) async {},
    );
  });

  group('索引', () {
    test('spine 保留 full spine 索引，noLinearSpine 单独放', () {
      expect(session.spine.length, 2);
      expect(session.noLinearSpine, isEmpty);
      expect(session.isLoaded, isTrue);
    });

    test('每个 spine 文件的目录锚点按目录顺序收集', () {
      expect(session.getAnchorsForSpine('OEBPS/c1.xhtml'), ['top', 's1']);
      expect(session.getAnchorsForSpine('OEBPS/c2.xhtml'), ['top']);
      expect(session.getAnchorsForSpine('OEBPS/none.xhtml'), isEmpty);
    });

    test('linear=false 的项进 noLinearSpine，但不影响 full spine 下标', () {
      final meta = EpubMeta(
        opfPath: 'OEBPS/content.opf',
        opfDir: 'OEBPS',
        title: 't',
        author: 'a',
        epubVersion: '3.0',
        manifest: const {},
        spine: [
          spineItem(0, 'OEBPS/c1.xhtml'),
          spineItem(1, 'OEBPS/footnote.xhtml', linear: false),
          spineItem(2, 'OEBPS/c2.xhtml'),
        ],
        toc: const [],
        direction: 0,
      );
      final s = BookSession(
        book: makeBook(),
        meta: meta,
        persistProgress:
            ({
              required int bookId,
              required int currentChapterIndex,
              required double progress,
              required double? scrollPosition,
            }) async {},
      );

      expect(s.spine.length, 3);
      expect(s.noLinearSpine.length, 1);
      expect(s.spine[2].href, 'OEBPS/c2.xhtml');
    });
  });

  group('目录项 → spine', () {
    test('叶子节点按 path 映射', () {
      expect(session.findSpineIndexForTocItem(chapter1), 0);
      expect(session.findSpineIndexForTocItem(chapter2), 1);
      expect(session.findSpineIndexForTocItem(section11), 0);
    });

    test('父节点没有 href 时下钻到第一个可跳后代', () {
      final group = TocItem(
        label: '第一卷',
        href: Href.empty,
        children: [chapter1],
      );
      expect(session.findSpineIndexForTocItem(group), 0);
    });

    test('指向 spine 之外时返回 null', () {
      final cover = TocItem(label: '封面', href: Href('OEBPS/cover.jpg'));
      expect(session.findSpineIndexForTocItem(cover), isNull);
      expect(
        session.findSpineIndexForTocItem(
          TocItem(label: '空分组', href: Href.empty),
        ),
        isNull,
      );
    });
  });

  group('URL → spine', () {
    test('完整虚拟 URL（带锚点）', () {
      expect(
        session.findSpineIndexByUrl(
          'epub://localhost/book/HASH/OEBPS/c1.xhtml#s1',
        ),
        0,
      );
    });

    test('相对路径 / 不带锚点', () {
      expect(session.findSpineIndexByUrl('OEBPS/c2.xhtml'), 1);
      expect(session.findSpineIndexByUrl('OEBPS/c2.xhtml#top'), 1);
    });

    test('别的书 / 不存在的路径返回 null', () {
      expect(
        session.findSpineIndexByUrl(
          'epub://localhost/book/OTHER/OEBPS/c1.xhtml',
        ),
        isNull,
      );
      expect(session.findSpineIndexByUrl('OEBPS/none.xhtml'), isNull);
    });

    test('getSpineItemUrl 与第 7 章虚拟协议格式一致', () {
      final url = session.getSpineItemUrl(1, 's1');
      expect(url, 'epub://localhost/book/HASH/OEBPS/c2.xhtml#s1');
    });
  });

  group('可见锚点 → 高亮', () {
    test('命中 top / 小节时返回对应目录项', () {
      session.updateActiveAnchors(['top']);
      final atTop = session.resolveActiveItems(0);
      expect(atTop, hasLength(1));
      expect(atTop.contains(chapter1), isTrue);

      session.updateActiveAnchors(['s1']);
      final atSection = session.resolveActiveItems(0);
      expect(atSection, hasLength(1));
      expect(atSection.contains(section11), isTrue);
    });

    test('没有可见锚点时用兜底项（章首目录项优先）', () {
      session.updateActiveAnchors([]);

      // 文件自身有章首目录项时，必须用它，而不是书名或上一章。
      final first = session.resolveActiveItems(0);
      expect(first.length, 1);
      expect(first.first.label, '第 1 章');

      // 修复前这里会串成「1.1 信息」（上一个已越过条目）。
      final second = session.resolveActiveItems(1);
      expect(second.length, 1);
      expect(second.first.label, '第 2 章');
    });

    test('第 2 章顶部会高亮第 2 章', () {
      session.updateActiveAnchors(['top']);
      final items = session.resolveActiveItems(1);
      expect(items, hasLength(1));
      expect(items.contains(chapter2), isTrue);
    });
  });
}
