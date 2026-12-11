/// EPUB 路径解析的公共实现。
String resolveEpubHref(String baseDir, String href) {
  var raw = href.split('#').first;
  raw = raw.split('?').first;

  // URL 解码：zip 里真实文件名可能是 "我的 第一章.xhtml"，而 OPF 里写的是 "我的%20第一章.xhtml"。
  String decoded;
  try {
    decoded = Uri.decodeFull(raw);
  } on ArgumentError {
    decoded = raw;
  }

  final segments = <String>[];

  // 以 '/' 开头 = 相对 zip 根，忽略 baseDir
  if (!decoded.startsWith('/') && baseDir.isNotEmpty) {
    segments.addAll(baseDir.split('/').where((s) => s.isNotEmpty));
  }

  for (final seg in decoded.split('/')) {
    if (seg.isEmpty || seg == '.') continue;
    if (seg == '..') {
      if (segments.isNotEmpty) segments.removeLast();
      continue;
    }
    segments.add(seg);
  }

  return segments.join('/');
}
