/// 把脚注的 HTML 片段转成可读纯文本。
String htmlToPlainText(String html) {
  if (html.isEmpty) return '';

  var text = html
      // 先去掉整段脚本/样式，否则里面的代码会变成正文
      .replaceAll(
        RegExp(r'<script[^>]*>[\s\S]*?</script>', caseSensitive: false),
        '',
      )
      .replaceAll(
        RegExp(r'<style[^>]*>[\s\S]*?</style>', caseSensitive: false),
        '',
      )
      // <br> 是唯一「换行但不产生块级边界」的标签，单独处理
      .replaceAll(RegExp(r'<\s*br\s*/?\s*>', caseSensitive: false), '\n')
      // 块级元素结束时补换行，避免两段文字粘成一行
      .replaceAll(
        RegExp(
          r'</\s*(p|div|li|h[1-6]|blockquote|tr|section|article)\s*>',
          caseSensitive: false,
        ),
        '\n',
      )
      // 其余标签直接剥掉
      .replaceAll(RegExp(r'<[^>]*>'), '');

  // 实体解码放在「剥完标签」之后：否则正文里的 &lt;script&gt; 会先变成 <script>，再被上一步误删。
  text = _decodeEntities(text);

  // 行内连续空白压成一个空格；
  text = text
      .replaceAll(RegExp(r'[ \t\f\v]+'), ' ')
      .replaceAll(RegExp(r' *\n *'), '\n')
      // 块级标签各补一个 \n，相邻两段就会天然产生两个；这里再压成一个，
      // 脚注弹窗的行距由 Text 自己控制，不需要空行。
      .replaceAll(RegExp(r'\n{2,}'), '\n')
      .trim();

  return text;
}

/// 解码常见的 HTML 实体 + 数字实体。
String _decodeEntities(String text) {
  const named = <String, String>{
    'nbsp': ' ',
    'amp': '&',
    'lt': '<',
    'gt': '>',
    'quot': '"',
    'apos': "'",
    'hellip': '…',
    'mdash': '—',
    'ndash': '–',
    'ldquo': '“',
    'rdquo': '”',
    'lsquo': '‘',
    'rsquo': '’',
    'middot': '·',
    'copy': '©',
  };

  var result = text.replaceAllMapped(RegExp(r'&([a-zA-Z][a-zA-Z0-9]{1,31});'), (
    match,
  ) {
    final name = match[1]!.toLowerCase();
    return named[name] ?? match[0]!;
  });

  // 十进制：&#8212;
  result = result.replaceAllMapped(RegExp(r'&#(\d{1,7});'), (match) {
    final code = int.tryParse(match[1]!);
    if (code == null || code < 0 || code > 0x10FFFF) return match[0]!;
    return String.fromCharCode(code);
  });

  // 十六进制：&#x2014;
  result = result.replaceAllMapped(RegExp(r'&#[xX]([0-9a-fA-F]{1,6});'), (
    match,
  ) {
    final code = int.tryParse(match[1]!, radix: 16);
    if (code == null || code < 0 || code > 0x10FFFF) return match[0]!;
    return String.fromCharCode(code);
  });

  return result;
}
