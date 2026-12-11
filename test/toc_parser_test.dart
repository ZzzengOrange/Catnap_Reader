import 'package:catnap/src/features/library/data/toc_parser.dart';
import 'package:catnap/src/features/library/domain/epub_toc.dart';
import 'package:flutter_test/flutter_test.dart';

/// NAV / NCX 三级降级的回归测试。
void main() {
  const navSample = '''
<html xmlns="http://www.w3.org/1999/xhtml"
      xmlns:epub="http://www.idpf.org/2007/ops">
<body>
  <nav epub:type="toc">
    <h1>目录</h1>
    <ol>
      <li>
        <a href="Text/chapter1.xhtml">第 1 章</a>
        <ol>
          <li><a href="Text/chapter1.xhtml#sec-1-1">1.1 信息</a></li>
          <li><span>纯分组</span></li>
        </ol>
      </li>
      <li><a href="Text/chapter2.xhtml">第 2 章</a></li>
    </ol>
  </nav>
  <nav epub:type="landmarks">
    <ol><li><a href="Text/cover.xhtml">封面</a></li></ol>
  </nav>
</body>
</html>
''';

  const ncxSample = '''
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/">
  <navMap>
    <navPoint>
      <navLabel><text>第 1 章</text></navLabel>
      <content src="Text/chapter1.xhtml"/>
      <navPoint>
        <navLabel><text>第 1 章</text></navLabel>
        <content src="Text/chapter1.xhtml"/>
      </navPoint>
      <navPoint>
        <navLabel><text>1.1 节</text></navLabel>
        <content src="Text/chapter1.xhtml#s1"/>
      </navPoint>
    </navPoint>
    <navPoint>
      <navLabel><text>第 2 章</text></navLabel>
      <content src="Text/chapter2.xhtml"/>
    </navPoint>
  </navMap>
</ncx>
''';

  group('NAV（EPUB 3）', () {
    List<TocItem> parseNav() => TocParser.parseFromZip(
      navHref: 'OEBPS/nav.xhtml',
      ncxHref: null,
      readText: (path) => path == 'OEBPS/nav.xhtml' ? navSample : null,
    );

    test('解析出多级树，相对路径拼成 zip 全路径，锚点保留', () {
      final toc = parseNav();

      expect(toc.length, 2);
      expect(toc[0].label, '第 1 章');
      expect(toc[0].children.length, 2);
      expect(
        toc[0].children[0].href.toString(),
        'OEBPS/Text/chapter1.xhtml#sec-1-1',
      );
      expect(toc[0].children[1].isNavigable, isFalse); // span 是纯分组
    });

    test('DFS 分配 id / parentId', () {
      final toc = parseNav();

      expect(toc[0].id, 0);
      expect(toc[0].parentId, -1);
      expect(toc[0].children[0].id, 1);
      expect(toc[0].children[0].parentId, 0);
      expect(toc[1].id, 3);
    });

    test('只认 epub:type=toc，landmarks 必须被过滤', () {
      final notToc = navSample.replaceAll(
        'epub:type="toc"',
        'epub:type="landmarks"',
      );
      final toc = TocParser.parseFromZip(
        navHref: 'OEBPS/nav.xhtml',
        ncxHref: null,
        readText: (_) => notToc,
      );

      expect(toc, isEmpty);
    });

    test('NAV 优先于 NCX（即使 NCX 也能解析）', () {
      final toc = TocParser.parseFromZip(
        navHref: 'OEBPS/nav.xhtml',
        ncxHref: 'OEBPS/toc.ncx',
        readText: (path) => path == 'OEBPS/nav.xhtml' ? navSample : ncxSample,
      );

      expect(toc.first.label, '第 1 章');
      // NCX 的父节点会被去重为空；
      expect(toc.first.isNavigable, isTrue);
    });
  });

  group('NCX（EPUB 2）', () {
    test('解析 navPoint，父节点与第一个孩子重复时让位', () {
      final toc = TocParser.parseFromZip(
        navHref: null,
        ncxHref: 'OEBPS/toc.ncx',
        readText: (path) => path == 'OEBPS/toc.ncx' ? ncxSample : null,
      );

      expect(toc.length, 2);
      expect(toc[0].label, '第 1 章');
      // 父节点和第一个孩子链接相同 → 父节点变成纯分组
      expect(toc[0].isNavigable, isFalse);
      expect(
        toc[0].children[1].href.toString(),
        'OEBPS/Text/chapter1.xhtml#s1',
      );
    });
  });

  group('spine 兜底', () {
    test('fromSpine 用线性章节编假目录', () {
      final toc = TocParser.fromSpine(['OEBPS/c1.xhtml', 'OEBPS/c2.xhtml']);

      expect(toc.length, 2);
      expect(toc[1].label, '第 2 节');
      expect(toc[1].href.path, 'OEBPS/c2.xhtml');
      expect(toc[1].id, 1);
    });

    test('NAV/NCX 都读不到时返回空列表，交给调用方兜底', () {
      final toc = TocParser.parseFromZip(
        navHref: 'OEBPS/nav.xhtml',
        ncxHref: 'OEBPS/toc.ncx',
        readText: (_) => null,
      );

      expect(toc, isEmpty);
    });
  });
}
