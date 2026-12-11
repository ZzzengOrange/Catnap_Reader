// EPUB 目录解析：NAV（EPUB 3）→ NCX（EPUB 2）→ spine 兜底，三级降级。

import 'package:xml/xml.dart';

import '../domain/epub_toc.dart';
import 'epub_path.dart';

/// 从 zip（或任意来源）按路径读文本；
typedef ZipTextReader = String? Function(String path);

class TocParser {
  /// EPUB 3 的 `epub:type` 命名空间。
  static const _opsNs = 'http://www.idpf.org/2007/ops';

  // 对外入口

  /// 三级降级的第 1、2 级：先 NAV 后 NCX。
  static List<TocItem> parseFromZip({
    required String? navHref,
    required String? ncxHref,
    required ZipTextReader readText,
  }) {
    // 第 1 级：EPUB 3 NAV（优先！
    if (navHref != null && navHref.isNotEmpty) {
      final raw = readText(navHref);
      if (raw != null) {
        final toc = _parseNav(raw, navHref);
        if (toc.isNotEmpty) return _assignIds(toc);
      }
    }

    // 第 2 级：EPUB 2 NCX
    if (ncxHref != null && ncxHref.isNotEmpty) {
      final raw = readText(ncxHref);
      if (raw != null) {
        final toc = _parseNcx(raw, ncxHref);
        if (toc.isNotEmpty) return _assignIds(toc);
      }
    }

    // 第 3 级交给调用方（spine 数据不在这个类里）
    return const <TocItem>[];
  }

  /// 第 3 级降级：用 spine 的线性顺序编一份「假目录」。
  static List<TocItem> fromSpine(List<String> linearSpinePaths) {
    final result = <TocItem>[];
    for (var i = 0; i < linearSpinePaths.length; i++) {
      result.add(
        TocItem(label: '第 ${i + 1} 节', href: Href(linearSpinePaths[i], 'top')),
      );
    }
    return _assignIds(result);
  }

  // EPUB 3 NAV

  /// 解析 nav.xhtml，取出 `<nav epub:type="toc">` 里的那棵树。
  static List<TocItem> _parseNav(String content, String navPath) {
    final XmlDocument doc;
    try {
      doc = XmlDocument.parse(content);
    } catch (_) {
      // NAV 解析失败不该让「打开书」整个失败 —— 退到 NCX 就好。
      return const <TocItem>[];
    }

    final baseDir = _dirOf(navPath);

    // 一个 XHTML 里可以有多个 <nav>（toc / landmarks / page-list / lot），只有 epub:type 里含完整单词 "toc" 的那个才是目录。
    final navElement = _findAll(doc, 'nav').where((element) {
      final epubType =
          element.getAttribute('type', namespace: _opsNs) ??
          element.getAttribute('epub:type') ??
          element.getAttribute('type');
      return _containsWholeWord(epubType, 'toc');
    }).firstOrNull;

    if (navElement == null) return const <TocItem>[];

    // 目录的根 <ol> 必须是 nav 的直接子元素。
    final rootOl = navElement.childElements
        .where((e) => e.localName == 'ol')
        .firstOrNull;
    if (rootOl == null) return const <TocItem>[];

    return _parseNavItems(
      rootOl.childElements.where((e) => e.localName == 'li'),
      0,
      baseDir,
      navPath,
    );
  }

  /// 递归解析 NAV 的 `<li>` 列表。
  static List<TocItem> _parseNavItems(
    Iterable<XmlElement> listItems,
    int depth,
    String baseDir,
    String navPath,
  ) {
    final items = <TocItem>[];

    for (final li in listItems) {
      // 一行的「标题 + 链接」是 li 的第一个 <a> 或 <span>。
      final labelElement = li.childElements
          .where((e) => e.localName == 'a' || e.localName == 'span')
          .firstOrNull;

      final text = labelElement?.innerText.trim() ?? '';
      final label = text.isNotEmpty ? text : '未命名章节';

      final hrefValue = labelElement?.localName == 'a'
          ? labelElement!.getAttribute('href')
          : null;

      Href href = Href.empty;
      if (hrefValue != null && hrefValue.trim().isNotEmpty) {
        final raw = hrefValue.trim();
        if (raw == '#') {
          // `href="#"` = 「就跳这份 nav 文档」，别丢掉这个信息。
          href = Href(navPath, 'top');
        } else {
          // 必须先拆 #anchor 再解析路径：resolveEpubHref 是给 spine 用的，它会剥掉 #（spine 只关心文件）。
          href = _hrefWithAnchor(baseDir, raw);
        }
      }

      // 子层：li 里再嵌一个 <ol>
      final nestedOl = li.childElements
          .where((e) => e.localName == 'ol')
          .firstOrNull;
      final children = nestedOl == null
          ? const <TocItem>[]
          : _parseNavItems(
              nestedOl.childElements.where((e) => e.localName == 'li'),
              depth + 1,
              baseDir,
              navPath,
            );

      items.add(
        TocItem(label: label, href: href, depth: depth, children: children),
      );
    }

    return items;
  }

  // EPUB 2 NCX

  /// 解析 toc.ncx，从 `<navMap>` 开始递归吃 `<navPoint>`。
  static List<TocItem> _parseNcx(String content, String ncxPath) {
    final XmlDocument doc;
    try {
      doc = XmlDocument.parse(content);
    } catch (_) {
      return const <TocItem>[];
    }

    final navMap = _findAll(doc, 'navMap').firstOrNull;
    if (navMap == null) return const <TocItem>[];

    return _parseNavPoints(
      navMap.childElements.where((e) => e.localName == 'navPoint'),
      0,
      _dirOf(ncxPath),
    );
  }

  /// 递归解析 `<navPoint>`。
  static List<TocItem> _parseNavPoints(
    Iterable<XmlElement> navPoints,
    int depth,
    String baseDir,
  ) {
    final items = <TocItem>[];

    for (final navPoint in navPoints) {
      final labelElement = navPoint.childElements
          .where((e) => e.localName == 'navLabel')
          .firstOrNull;
      final contentElement = navPoint.childElements
          .where((e) => e.localName == 'content')
          .firstOrNull;

      // 一个 navPoint 必须有 label；
      if (labelElement == null) continue;

      final labelText =
          labelElement.childElements
              .where((e) => e.localName == 'text')
              .firstOrNull
              ?.innerText
              .trim() ??
          '';
      final label = labelText.isNotEmpty ? labelText : '未命名章节';

      Href href = Href.empty;
      final src = contentElement?.getAttribute('src') ?? '';
      if (src.trim().isNotEmpty) {
        href = _hrefWithAnchor(baseDir, src.trim());
      }

      // 子层：navPoint 里再嵌 navPoint
      final children = _parseNavPoints(
        navPoint.childElements.where((e) => e.localName == 'navPoint'),
        depth + 1,
        baseDir,
      );

      // 去重技巧：很多书的 NCX 父节点和第一个孩子链接一模一样，UI 上会出现两行一样的文字。
      if (children.isNotEmpty && children.first.href == href) {
        href = Href.empty;
      }

      items.add(
        TocItem(label: label, href: href, depth: depth, children: children),
      );
    }

    return items;
  }

  // 工具函数

  /// 取路径的目录部分：`OEBPS/toc.ncx` → `OEBPS`；
  static String _dirOf(String path) {
    final index = path.lastIndexOf('/');
    return index < 0 ? '' : path.substring(0, index);
  }

  /// 把 `Text/ch1.xhtml#sec1` 变成 `Href('OEBPS/Text/ch1.xhtml', 'sec1')`。
  static Href _hrefWithAnchor(String baseDir, String raw) {
    final hashIndex = raw.indexOf('#');
    final rawPath = hashIndex < 0 ? raw : raw.substring(0, hashIndex);
    var anchor = hashIndex < 0 ? '' : raw.substring(hashIndex + 1);

    // 锚点也可能被百分号编码（例如空格），JS 的 getElementById 需要原文
    if (anchor.isNotEmpty) {
      try {
        anchor = Uri.decodeComponent(anchor);
      } on ArgumentError {
        // 非法转义：保持原样
      }
    }

    return Href(
      resolveEpubHref(baseDir, rawPath),
      anchor.isEmpty ? 'top' : anchor,
    );
  }

  /// 把所有后代元素里 localName 命中的挑出来 —— 不关心命名空间前缀。
  static Iterable<XmlElement> _findAll(XmlNode node, String localName) {
    return node.descendantElements.where((e) => e.localName == localName);
  }

  /// 判断 `properties` 里是否含某个完整单词。
  static bool _containsWholeWord(String? value, String word) {
    if (value == null || value.trim().isEmpty) return false;
    final pattern = RegExp(
      '\\b${RegExp.escape(word)}\\b',
      caseSensitive: false,
    );
    return pattern.hasMatch(value);
  }

  /// DFS 给整棵树编号：id 按访问顺序 0,1,2...，parentId 指回父节点（顶层 -1）。
  static List<TocItem> _assignIds(List<TocItem> roots) {
    var counter = 0;
    void visit(TocItem item, int parentId) {
      item.id = counter++;
      item.parentId = parentId;
      for (final child in item.children) {
        visit(child, item.id);
      }
    }

    for (final root in roots) {
      visit(root, -1);
    }
    return roots;
  }
}
