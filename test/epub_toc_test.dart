import 'package:catnap/src/features/library/domain/epub_toc.dart';
import 'package:flutter_test/flutter_test.dart';

/// 目录值对象 / 树的回归测试。
void main() {
  group('Href', () {
    test('内容相同即相等（值对象契约）', () {
      expect(Href('a.xhtml', 'top'), Href('a.xhtml', 'top'));
      expect(Href('a.xhtml', 'top').hashCode, Href('a.xhtml', 'top').hashCode);
    });

    test('path / anchor 任一不同就不相等', () {
      expect(Href('a.xhtml', 'top'), isNot(Href('b.xhtml', 'top')));
      expect(Href('a.xhtml', 'top'), isNot(Href('a.xhtml', 'sec1')));
    });

    test('parse 拆分锚点，缺省为 top', () {
      expect(
        Href.parse('OEBPS/ch1.xhtml#sec1'),
        Href('OEBPS/ch1.xhtml', 'sec1'),
      );
      expect(Href.parse('OEBPS/ch1.xhtml'), Href('OEBPS/ch1.xhtml', 'top'));
      expect(Href.parse('OEBPS/ch1.xhtml#'), Href('OEBPS/ch1.xhtml', 'top'));
    });

    test('empty 用作纯分组节点的空位置', () {
      expect(Href.empty.isEmpty, isTrue);
      expect(Href('a.xhtml').isEmpty, isFalse);
    });

    test('可以当 Map 键（锚点反查依赖它）', () {
      final map = <Href, int>{Href('a.xhtml', 'sec1'): 7};
      expect(map[Href('a.xhtml', 'sec1')], 7);
      expect(map[Href('a.xhtml', 'sec2')], isNull);
    });
  });

  group('TocItem', () {
    TocItem buildTree() {
      final child1 = TocItem(
        label: '1.1 节',
        href: Href('c1.xhtml', 's1'),
        depth: 1,
      );
      final group = TocItem(label: '第一卷', href: Href.empty, children: [child1]);
      final chapter1 = TocItem(
        label: '第 1 章',
        href: Href('c1.xhtml'),
        children: [group],
      );
      final chapter2 = TocItem(
        label: '第 2 章',
        href: Href('c2.xhtml'),
        depth: 0,
      );
      return TocItem(
        label: '目录根',
        href: Href.empty,
        children: [chapter1, chapter2],
      );
    }

    test('flatten 跳过纯分组节点，safeFlatten 全部保留', () {
      final root = buildTree();
      expect(root.flatten().map((e) => e.label).toList(), [
        '第 1 章',
        '1.1 节',
        '第 2 章',
      ]);
      expect(root.safeFlatten().length, 5);
    });

    test('firstNavigable 会下钻过无链接的父节点', () {
      final root = buildTree();
      final group = root.children.first.children.first;
      expect(group.isNavigable, isFalse);
      expect(group.firstNavigable()?.label, '1.1 节');
    });

    test('没有可跳后代时 firstNavigable 返回 null', () {
      final group = TocItem(label: '空分组', href: Href.empty);
      expect(group.firstNavigable(), isNull);
    });
  });
}
