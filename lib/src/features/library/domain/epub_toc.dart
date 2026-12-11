// EPUB 目录的数据模型。

/// 一个「书内位置」：文件路径 + 章内锚点。
class Href {
  /// zip 内的完整路径（已包含 OPF 所在目录），例如 `OEBPS/Text/ch1.xhtml`。
  final String path;

  /// 章内锚点（HTML 里的 `id`）。
  final String anchor;

  const Href(this.path, [this.anchor = 'top']);

  /// 表示「没有位置」的空 href —— 纯分组节点（只有标题、没有链接）用它。
  static const Href empty = Href('', 'top');

  bool get isEmpty => path.isEmpty;

  /// 把 `chapter1.xhtml#sec2` 拆成 `Href('chapter1.xhtml', 'sec2')`。
  factory Href.parse(String raw) {
    final index = raw.indexOf('#');
    if (index < 0) return Href(raw, 'top');
    final path = raw.substring(0, index);
    final anchor = raw.substring(index + 1);
    return Href(path, anchor.isEmpty ? 'top' : anchor);
  }

  @override
  bool operator ==(Object other) =>
      other is Href && other.path == path && other.anchor == anchor;

  @override
  int get hashCode => Object.hash(path, anchor);

  @override
  String toString() => '$path#$anchor';
}

/// 目录树里的一个节点。
class TocItem {
  /// 在整棵目录树里的唯一编号，DFS 顺序，从 0 开始。
  int id;

  final String label;

  /// 指向的位置。
  final Href href;

  /// 缩进层级，0 = 顶层。
  final int depth;

  /// 父节点 id；
  int parentId;

  /// 子节点。
  final List<TocItem> children;

  TocItem({
    required this.label,
    required this.href,
    this.depth = 0,
    this.id = -1,
    this.parentId = -1,
    List<TocItem>? children,
  }) : children = children ?? <TocItem>[];

  bool get hasChildren => children.isNotEmpty;

  /// 可点击：有真实位置才算能跳。
  bool get isNavigable => href.path.isNotEmpty;

  /// 深度优先摊平成一条列表，跳过没有 href 的纯分组节点。
  List<TocItem> flatten() {
    final result = <TocItem>[];
    if (!href.isEmpty) result.add(this);
    for (final child in children) {
      result.addAll(child.flatten());
    }
    return result;
  }

  /// 深度优先摊平，全部保留（包括纯分组节点）。
  List<TocItem> safeFlatten() {
    final result = <TocItem>[this];
    for (final child in children) {
      result.addAll(child.safeFlatten());
    }
    return result;
  }

  /// 整棵子树（含自己）里，第一个有真实 href 的节点。
  TocItem? firstNavigable() {
    if (!href.isEmpty) return this;
    for (final child in children) {
      final found = child.firstNavigable();
      if (found != null) return found;
    }
    return null;
  }

  @override
  String toString() =>
      'TocItem(id=$id, label="$label", href=$href, depth=$depth, '
      'parentId=$parentId, children=${children.length})';
}
