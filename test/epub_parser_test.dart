import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:catnap/src/features/library/data/epub_parser.dart';
import 'package:flutter_test/flutter_test.dart';

/// 解析器的回归测试。
void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('epub_test_');
  });

  tearDown(() async {
    if (tempDir.existsSync()) await tempDir.delete(recursive: true);
  });

  test('能解析出 spine 顺序，并且正文能被读出来', () async {
    // Arrange：造一本 3 章的最小 epub
    final epubPath = _writeMinimalEpub(
      tempDir.path,
      title: '三体',
      author: '刘慈欣',
      chapters: ['第一章', '第二章', '第三章'],
    );

    final parser = EpubParser();
    final meta = await parser.open(epubPath);

    // Assert：结构
    expect(meta.title, '三体');
    expect(meta.author, '刘慈欣');
    expect(meta.epubVersion, '2.0');
    expect(meta.spine.length, 3);
    expect(meta.direction, 0); // ltr
    expect(meta.hasEncryption, isFalse);

    // href 必须是「带目录前缀的 zip 内全路径」。
    expect(meta.spine[0].href, 'OEBPS/chapter0.xhtml');
    expect(meta.spine[1].href, 'OEBPS/chapter1.xhtml');
    expect(meta.spine[0].index, 0);
    expect(meta.spine[0].linear, isTrue);
    expect(meta.spine[0].mediaType, 'application/xhtml+xml');

    expect(meta.toc.length, 3);
    expect(meta.toc.first.label, '第 1 节');
    expect(meta.toc.first.href.path, 'OEBPS/chapter0.xhtml');

    // manifest 里也是全路径
    expect(meta.manifest['chapter0'], 'OEBPS/chapter0.xhtml');

    // Assert：正文
    final text = parser.readChapterText(1);
    expect(text, contains('第二章'));

    // Assert：越界要报错（而不是静默返回空串）
    expect(() => parser.readChapterText(99), throwsRangeError);
    expect(() => parser.readChapterText(-1), throwsRangeError);

    parser.close();
  });

  test('OPF 在根目录时也能解析（container.xml 缺失的降级策略）', () async {
    final epubPath = _writeFlatEpub(tempDir.path);

    final parser = EpubParser();
    final meta = await parser.open(epubPath);

    expect(meta.opfPath, 'content.opf');
    expect(meta.opfDir, ''); // 根目录 → 空串
    expect(meta.spine.length, 1);
    expect(meta.spine[0].href, 'chapter1.xhtml');
    expect(parser.readChapterText(0), contains('Flat'));

    parser.close();
  });

  test('linear="no" 的项被保留但 linear 为 false', () async {
    final epubPath = _writeMinimalEpub(
      tempDir.path,
      title: '带脚注的书',
      author: '某人',
      chapters: ['正文', '脚注页'],
      noLinearIndexes: {1},
      direction: 'rtl',
    );

    final parser = EpubParser();
    final meta = await parser.open(epubPath);

    expect(meta.spine.length, 2);
    expect(meta.spine[0].linear, isTrue);
    expect(meta.spine[1].linear, isFalse);
    // 顺序导航只走 linear 的那些
    expect(meta.linearSpine.length, 1);
    // rtl 解析成 1
    expect(meta.direction, 1);

    parser.close();
  });

  test('spine 指向 manifest 里不存在的 id 时跳过，不影响其余章节', () async {
    final epubPath = _writeBrokenSpineEpub(tempDir.path);

    final parser = EpubParser();
    final meta = await parser.open(epubPath);

    // 3 个 itemref，其中 1 个是脏数据 → 只剩 2 章，且编号连续
    expect(meta.spine.length, 2);
    expect(meta.spine.map((e) => e.index).toList(), [0, 1]);
    expect(meta.spine[1].href, 'OEBPS/ch2.xhtml');

    parser.close();
  });

  test('EPUB 3：从 nav.xhtml 解析出多级目录', () async {
    final epubPath = _writeTocEpub(tempDir.path, useNav: true);

    final parser = EpubParser();
    final meta = await parser.open(epubPath);

    expect(meta.toc.length, 2);
    expect(meta.toc[0].label, '第一章');
    expect(meta.toc[0].children.length, 1);
    expect(
      meta.toc[0].children.first.href.toString(),
      'OEBPS/Text/ch0.xhtml#s1',
    );
    // NAV 的唯一线索：manifest 的 properties 必须被保留
    expect(meta.manifestProperties['nav'], 'nav');

    parser.close();
  });

  test('EPUB 2：从 toc.ncx 解析目录，父节点重复时让位', () async {
    final epubPath = _writeTocEpub(tempDir.path, useNav: false);

    final parser = EpubParser();
    final meta = await parser.open(epubPath);

    expect(meta.toc.length, 2);
    expect(meta.toc[0].label, '第一章');
    // 父节点和第一个孩子链接相同 → 父节点不可跳
    expect(meta.toc[0].isNavigable, isFalse);
    expect(meta.toc[0].children[1].href.toString(), 'OEBPS/Text/ch0.xhtml#s1');

    parser.close();
  });

  test('resolveHref 处理 .. / 锚点 / 百分号编码', () {
    // 同级文件
    expect(
      EpubParser.resolveHref('OEBPS/Text', 'ch1.xhtml'),
      'OEBPS/Text/ch1.xhtml',
    );
    expect(
      EpubParser.resolveHref('OEBPS/Text', '../Images/cover.jpg'),
      'OEBPS/Images/cover.jpg',
    );
    // 锚点要去掉
    expect(
      EpubParser.resolveHref('OEBPS', 'ch1.xhtml#sec2'),
      'OEBPS/ch1.xhtml',
    );
    // 以 / 开头 = 相对 zip 根
    expect(
      EpubParser.resolveHref('OEBPS/Text', '/Images/a.png'),
      'Images/a.png',
    );
    // OPF 在根目录
    expect(EpubParser.resolveHref('', 'Text/ch1.xhtml'), 'Text/ch1.xhtml');
    // URL 编码 → 还原成 zip 里的真实文件名
    expect(
      EpubParser.resolveHref('OEBPS', 'my%20chapter.xhtml'),
      'OEBPS/my chapter.xhtml',
    );
    expect(EpubParser.resolveHref('正文', '第一章.xhtml'), '正文/第一章.xhtml');
  });

  test('关闭后再读会抛 StateError（防止页面销毁后误用）', () async {
    final epubPath = _writeMinimalEpub(
      tempDir.path,
      title: 't',
      author: 'a',
      chapters: ['c1'],
    );

    final parser = EpubParser();
    await parser.open(epubPath);
    parser.close();

    expect(parser.isOpen, isFalse);
    expect(() => parser.meta, throwsStateError);
    // 幂等：重复 close 不能炸
    parser.close();
  });
}

// 样本构造

/// 造一本「标准结构」的 epub：`mimetype` + `META-INF/container.xml` + `OEBPS/content.opf` + `OEBPS/*.xhtml`
String _writeMinimalEpub(
  String dir, {
  required String title,
  required String author,
  required List<String> chapters,
  Set<int> noLinearIndexes = const {},
  String direction = 'ltr',
}) {
  final archive = Archive();

  // 1) mimetype：规范要求它是 zip 里第一个文件且不压缩。
  archive.addFile(ArchiveFile.string('mimetype', 'application/epub+zip'));

  // 2) META-INF/container.xml —— 唯一标准的「OPF 在哪」指路牌
  const containerXml = '''<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>''';
  archive.addFile(ArchiveFile.string('META-INF/container.xml', containerXml));

  // 3) OEBPS/content.opf
  final manifestItems = StringBuffer();
  final spineItems = StringBuffer();
  for (var i = 0; i < chapters.length; i++) {
    manifestItems.writeln(
      '    <item id="chapter$i" href="chapter$i.xhtml" '
      'media-type="application/xhtml+xml"/>',
    );
    final linearAttr = noLinearIndexes.contains(i) ? ' linear="no"' : '';
    spineItems.writeln('    <itemref idref="chapter$i"$linearAttr/>');
  }

  final opf =
      '''<?xml version="1.0" encoding="UTF-8"?>
<package version="2.0" xmlns="http://www.idpf.org/2007/opf">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>$title</dc:title>
    <dc:creator>$author</dc:creator>
  </metadata>
  <manifest>
$manifestItems  </manifest>
  <spine page-progression-direction="$direction">
$spineItems  </spine>
</package>''';
  archive.addFile(ArchiveFile.string('OEBPS/content.opf', opf));

  // 4) 每一章的正文
  for (var i = 0; i < chapters.length; i++) {
    archive.addFile(
      ArchiveFile.string(
        'OEBPS/chapter$i.xhtml',
        '<?xml version="1.0" encoding="utf-8"?>\n'
            '<!DOCTYPE html>\n'
            '<html xmlns="http://www.w3.org/1999/xhtml">\n'
            '<head><title>${chapters[i]}</title></head>\n'
            '<body><h1>${chapters[i]}</h1><p>这是第 ${i + 1} 章的正文。</p></body>\n'
            '</html>',
      ),
    );
  }

  final path = '$dir/minimal.epub';
  File(path).writeAsBytesSync(Uint8List.fromList(ZipEncoder().encode(archive)));
  return path;
}

/// 造一本「OPF 在根目录、没有 container.xml」的不规范 epub。
String _writeFlatEpub(String dir) {
  final archive = Archive();
  const opf = '''<?xml version="1.0" encoding="UTF-8"?>
<package version="2.0" xmlns="http://www.idpf.org/2007/opf">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>不规范的书</dc:title>
  </metadata>
  <manifest>
    <item id="ch1" href="chapter1.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine><itemref idref="ch1"/></spine>
</package>''';
  archive.addFile(ArchiveFile.string('content.opf', opf));
  archive.addFile(
    ArchiveFile.string(
      'chapter1.xhtml',
      '<html><body><h1>Flat</h1></body></html>',
    ),
  );

  final path = '$dir/flat.epub';
  File(path).writeAsBytesSync(Uint8List.fromList(ZipEncoder().encode(archive)));
  return path;
}

/// 造一本 spine 里混着脏数据（指向不存在的 id）的 epub。
String _writeBrokenSpineEpub(String dir) {
  final archive = Archive();
  archive.addFile(ArchiveFile.string('mimetype', 'application/epub+zip'));
  archive.addFile(
    ArchiveFile.string(
      'META-INF/container.xml',
      '<?xml version="1.0" encoding="UTF-8"?>'
          '<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
          '<rootfiles><rootfile full-path="OEBPS/content.opf"/></rootfiles>'
          '</container>',
    ),
  );

  const opf = '''<?xml version="1.0" encoding="UTF-8"?>
<package version="3.0" xmlns="http://www.idpf.org/2007/opf">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>脏数据</dc:title>
  </metadata>
  <manifest>
    <item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
    <item id="c2" href="ch2.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine>
    <itemref idref="c1"/>
    <itemref idref="ghost"/>
    <itemref idref="c2"/>
  </spine>
</package>''';
  archive.addFile(ArchiveFile.string('OEBPS/content.opf', opf));
  archive.addFile(
    ArchiveFile.string('OEBPS/ch1.xhtml', '<html><body>one</body></html>'),
  );
  archive.addFile(
    ArchiveFile.string('OEBPS/ch2.xhtml', '<html><body>two</body></html>'),
  );

  final path = '$dir/broken.epub';
  File(path).writeAsBytesSync(Uint8List.fromList(ZipEncoder().encode(archive)));
  return path;
}

/// 造一本带目录的 epub：NAV（EPUB 3）或 NCX（EPUB 2）。
String _writeTocEpub(String dir, {required bool useNav}) {
  final archive = Archive();
  archive.addFile(ArchiveFile.string('mimetype', 'application/epub+zip'));
  archive.addFile(
    ArchiveFile.string(
      'META-INF/container.xml',
      '<?xml version="1.0" encoding="UTF-8"?>'
          '<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
          '<rootfiles><rootfile full-path="OEBPS/content.opf"/></rootfiles>'
          '</container>',
    ),
  );

  final navItem = useNav
      ? '<item id="nav" href="nav.xhtml" '
            'media-type="application/xhtml+xml" properties="nav"/>'
      : '';
  final ncxItem = useNav
      ? ''
      : '<item id="ncx" href="toc.ncx" '
            'media-type="application/x-dtbncx+xml"/>';
  final spineAttr = useNav ? '' : ' toc="ncx"';

  final opf =
      '''<?xml version="1.0" encoding="UTF-8"?>
<package version="${useNav ? '3.0' : '2.0'}" xmlns="http://www.idpf.org/2007/opf">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>目录书</dc:title><dc:creator>某人</dc:creator>
  </metadata>
  <manifest>
    $navItem
    $ncxItem
    <item id="c0" href="Text/ch0.xhtml" media-type="application/xhtml+xml"/>
    <item id="c1" href="Text/ch1.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine$spineAttr><itemref idref="c0"/><itemref idref="c1"/></spine>
</package>''';
  archive.addFile(ArchiveFile.string('OEBPS/content.opf', opf));

  const nav = '''<html xmlns="http://www.w3.org/1999/xhtml"
      xmlns:epub="http://www.idpf.org/2007/ops">
<body><nav epub:type="toc"><ol>
  <li><a href="Text/ch0.xhtml">第一章</a>
    <ol><li><a href="Text/ch0.xhtml#s1">1.1 节</a></li></ol>
  </li>
  <li><a href="Text/ch1.xhtml">第二章</a></li>
</ol></nav></body></html>''';

  const ncx = '''<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/"><navMap>
  <navPoint>
    <navLabel><text>第一章</text></navLabel>
    <content src="Text/ch0.xhtml"/>
    <navPoint><navLabel><text>第一章</text></navLabel>
      <content src="Text/ch0.xhtml"/></navPoint>
    <navPoint><navLabel><text>1.1 节</text></navLabel>
      <content src="Text/ch0.xhtml#s1"/></navPoint>
  </navPoint>
  <navPoint><navLabel><text>第二章</text></navLabel>
    <content src="Text/ch1.xhtml"/></navPoint>
</navMap></ncx>''';

  if (useNav) {
    archive.addFile(ArchiveFile.string('OEBPS/nav.xhtml', nav));
  } else {
    archive.addFile(ArchiveFile.string('OEBPS/toc.ncx', ncx));
  }
  archive.addFile(
    ArchiveFile.string(
      'OEBPS/Text/ch0.xhtml',
      '<html><body><h1 id="s1">一章</h1></body></html>',
    ),
  );
  archive.addFile(
    ArchiveFile.string(
      'OEBPS/Text/ch1.xhtml',
      '<html><body><h1>二章</h1></body></html>',
    ),
  );

  final path = '$dir/${useNav ? 'nav' : 'ncx'}.epub';
  File(path).writeAsBytesSync(Uint8List.fromList(ZipEncoder().encode(archive)));
  return path;
}
