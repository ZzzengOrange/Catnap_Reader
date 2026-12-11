import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:catnap/src/features/library/data/epub_import_workers.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// 真实 EPUB 的元数据字段带 `dc:` 前缀（如 `<dc:title>`）。
/// 这里锁住「必须按 localName 匹配」——否则书名会退化成文件名。
void main() {
  test('解析 dc: 前缀的 title/creator/description', () async {
    final dir = await Directory.systemTemp.createTemp('epub_dc_');
    final path = p.join(dir.path, 'dc.epub');

    const opf = '''<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>义妹生活 第一卷</dc:title>
    <dc:creator>三河ごーすと</dc:creator>
    <dc:description>测试简介</dc:description>
    <dc:language>zh</dc:language>
  </metadata>
  <manifest>
    <item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine>
    <itemref idref="c1"/>
  </spine>
</package>''';

    const container = '''<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>''';

    List<int> bytes(String s) => utf8.encode(s);
    final archive = Archive();
    for (final entry in {
      'mimetype': 'application/epub+zip',
      'META-INF/container.xml': container,
      'OEBPS/content.opf': opf,
      'OEBPS/c1.xhtml': '<html><body>正文</body></html>',
    }.entries) {
      final data = bytes(entry.value);
      archive.addFile(ArchiveFile(entry.key, data.length, data));
    }
    await File(path).writeAsBytes(ZipEncoder().encode(archive));

    final result = await EpubImportWorkers.parseEpub(
      ParseParams(filePath: path, originalFileName: 'fallback.epub'),
    );

    expect(result.title, '义妹生活 第一卷');
    expect(result.author, '三河ごーすと');
    expect(result.description, '测试简介');
    expect(result.totalChapters, 1);

    await dir.delete(recursive: true);
  });
}
