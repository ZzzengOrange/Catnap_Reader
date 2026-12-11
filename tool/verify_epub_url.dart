// URL codec 的纯 Dart 验证（不需要 flutter_tester）。
//
//   dart run tool/verify_epub_url.dart
//
// 守两件事：
// 1. URL 形状与第 7 章以来的约定逐字符一致（改 codec 不能悄悄改协议）；
// 2. 生成端与解析端互为逆运算，且不会把「别的书」的链接当成自己的。

import 'package:catnap/src/features/reader/data/epub_url.dart';

int _passed = 0;

void check(bool condition, String name) {
  if (!condition) {
    throw StateError('FAIL: $name');
  }
  _passed++;
}

void main() {
  const hash = 'HASH';
  const path = 'OEBPS/Text/c1.xhtml';

  // ① 形状：与旧 EpubWebViewHandler.getBaseUrl/getFileUrl 的输出逐字符相等
  check(
    EpubUrl.baseUrl() == 'epub://localhost/book/index.html',
    'baseUrl 形状',
  );
  check(
    EpubUrl.fileUrl(hash, path) == 'epub://localhost/book/HASH/OEBPS/Text/c1.xhtml',
    'fileUrl 无锚点',
  );
  check(
    EpubUrl.fileUrl(hash, path, anchor: 'n1') ==
        'epub://localhost/book/HASH/OEBPS/Text/c1.xhtml#n1',
    'fileUrl 带锚点',
  );
  check(
    EpubUrl.fileUrl(hash, path, anchor: '') ==
        'epub://localhost/book/HASH/OEBPS/Text/c1.xhtml',
    'fileUrl 空锚点不加 #',
  );

  // ② 导航语义：锚点缺省补 top
  check(
    EpubUrl.chapterUrl(hash, path) ==
        'epub://localhost/book/HASH/OEBPS/Text/c1.xhtml#top',
    'chapterUrl 缺省补 top',
  );
  check(
    EpubUrl.chapterUrl(hash, path, anchor: '') ==
        'epub://localhost/book/HASH/OEBPS/Text/c1.xhtml#top',
    'chapterUrl 空锚点也补 top',
  );
  check(
    EpubUrl.chapterUrl(hash, path, anchor: 's1') ==
        'epub://localhost/book/HASH/OEBPS/Text/c1.xhtml#s1',
    'chapterUrl 指定锚点',
  );

  // ③ encodeFull：空格被编码，结构字符保留
  check(
    EpubUrl.fileUrl(hash, 'OEBPS/a b.xhtml') ==
        'epub://localhost/book/HASH/OEBPS/a%20b.xhtml',
    'encodeFull 编码空格',
  );

  // ④ 判定与解析
  final own = Uri.parse('epub://localhost/book/HASH/OEBPS/Text/c1.xhtml#top');
  final other = Uri.parse('epub://localhost/book/OTHER/OEBPS/Text/c1.xhtml');
  final web = Uri.parse('https://example.com/x');

  check(EpubUrl.isBookRequest(own), 'isBookRequest 命中本书');
  check(EpubUrl.isBookRequest(web) == false, 'isBookRequest 拒绝 https');
  check(
    EpubUrl.isBookRequest(Uri.parse('epub://localhost/fonts/x.ttf')) == false,
    'isBookRequest 只放行 /book/',
  );

  check(EpubUrl.belongsTo(own, hash), 'belongsTo 命中本书');
  check(EpubUrl.belongsTo(other, hash) == false, 'belongsTo 拒绝别的书');
  check(EpubUrl.belongsTo(web, hash) == false, 'belongsTo 拒绝 https');

  // `Uri.path` 不含 fragment，所以锚点天然被剥掉（渲染层仍保留一次 split('#') 兜底）
  check(
    EpubUrl.relativePathOf(own, hash) == 'OEBPS/Text/c1.xhtml',
    'relativePathOf 不含 fragment',
  );
  check(EpubUrl.relativePathOf(other, hash) == null, 'relativePathOf 跨书返回 null');

  // %20 必须还原成空格，否则 Rust 侧按 zip 内路径查不到条目
  check(
    EpubUrl.relativePathOf(
          Uri.parse('epub://localhost/book/HASH/OEBPS/a%20b.xhtml'),
          hash,
        ) ==
        'OEBPS/a b.xhtml',
    'relativePathOf 解码 %20',
  );

  // ⑤ 书内链接 → 相对路径（pathSegments 版，与 relativePathOf 行为可不同）
  check(
    EpubUrl.relativePathFromBookUrl(
          'epub://localhost/book/HASH/OEBPS/Text/c2.xhtml#s1',
          hash,
        ) ==
        'OEBPS/Text/c2.xhtml',
    'relativePathFromBookUrl 剥掉锚点与 hash 段',
  );
  check(
    EpubUrl.relativePathFromBookUrl(
          'epub://localhost/book/OTHER/OEBPS/Text/c2.xhtml',
          hash,
        ) ==
        null,
    'relativePathFromBookUrl 拒绝别的书',
  );
  check(
    EpubUrl.relativePathFromBookUrl('OEBPS/Text/c2.xhtml', hash) == null,
    'relativePathFromBookUrl 不处理相对路径',
  );

  // ⑥ 生成 → 解析 回环：同一 href 出去再回来必须相等
  for (final href in [
    'OEBPS/Text/c1.xhtml',
    'OEBPS/Images/图 1.jpg',
    'Text/a+b.xhtml',
  ]) {
    final url = EpubUrl.chapterUrl(hash, href);
    check(
      EpubUrl.relativePathFromBookUrl(url, hash) == href,
      '回环：$href',
    );
  }

  // ④ Stage 4A-⑦：外部 http(s) 子资源判定（拦截器据此阻断）
  for (final raw in <String>[
    'https://tracker.example.com/p.gif',
    'http://cdn.example.com/font.woff2',
  ]) {
    check(EpubUrl.isExternalHttp(Uri.parse(raw)), '外链应判定为外部：$raw');
  }
  for (final raw in <String>[
    'epub://localhost/book/HASH/OEBPS/Text/c1.xhtml',
    'data:image/png;base64,AAAA',
  ]) {
    check(!EpubUrl.isExternalHttp(Uri.parse(raw)), '非 http 不应判为外部：$raw');
  }

  // ignore: avoid_print
  print('verify_epub_url: $_passed 项通过');
}
