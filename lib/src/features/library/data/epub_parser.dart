import 'dart:convert';

// 只导 archive.dart 就够了：它已经 re-export 了 InputFileStream / ZipDecoder，再导 archive_io.dart 只会重复引入同一批声明。
import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import '../domain/epub_toc.dart';
import 'epub_path.dart';
import 'toc_parser.dart';

// 数据模型

/// 阅读顺序里的一项 —— 一份正文文档（俗称「一章」）。
class SpineItem {
  /// 在 spine 里的位置，从 0 开始。
  ///
  /// 不是 XML `<itemref>` 的下标：跳过脏数据后按已收录条目数连续编号。
  final int index;

  /// zip 内的全路径（已和 OPF 所在目录拼好），例如 `OEBPS/Text/chapter1.xhtml`，而不是 OPF 里写的 `Text/chapter1.xhtml`。
  final String href;

  /// OPF manifest 里那条记录的 id（反查用，例如查 media-type / properties）。
  final String idref;

  /// media-type，通常就是 `application/xhtml+xml`
  final String mediaType;

  /// spine 的 `linear` 属性：false 表示「非正文」（例如脚注页、附录），顺序导航时应当跳过。
  final bool linear;

  const SpineItem({
    required this.index,
    required this.href,
    required this.idref,
    required this.mediaType,
    required this.linear,
  });

  @override
  String toString() => 'SpineItem(#$index, $href, linear: $linear)';
}

/// 一本 EPUB 的「骨架」。
class EpubMeta {
  /// OPF 文件在 zip 内的完整路径，例如 `OEBPS/content.opf`
  final String opfPath;

  /// OPF 所在的目录，用来把 manifest 里的相对 href 拼成 zip 内全路径。
  final String opfDir;

  final String title;
  final String author;
  final String epubVersion;

  /// id -> zip 内全路径（已和 [opfDir] 拼好）
  final Map<String, String> manifest;

  /// id -> manifest 的 `properties` 原始字符串。
  final Map<String, String> manifestProperties;

  /// 阅读顺序（未过滤 `linear == false` 的项）
  final List<SpineItem> spine;

  /// 解析出的目录树。
  final List<TocItem> toc;

  /// 翻页方向：0 = 从左到右（LTR），1 = 从右到左（RTL，竖排/日漫常见）
  final int direction;

  /// zip 里是否存在 `META-INF/encryption.xml`。
  final bool hasEncryption;

  const EpubMeta({
    required this.opfPath,
    required this.opfDir,
    required this.title,
    required this.author,
    required this.epubVersion,
    required this.manifest,
    required this.spine,
    required this.direction,
    this.manifestProperties = const {},
    this.toc = const [],
    this.hasEncryption = false,
  });

  /// 可以按顺序翻的章节（跳过 `linear="no"`）。
  List<SpineItem> get linearSpine =>
      spine.where((item) => item.linear).toList(growable: false);

  /// 总章数（含非正文项，用于工具栏显示 `3 / 37`）
  int get chapterCount => spine.length;

  @override
  String toString() =>
      'EpubMeta("$title", $author, v$epubVersion, '
      '${spine.length} 章 / ${toc.length} 个目录根)';
}

// 解析器

class EpubParser {
  Archive? _archive;

  /// 打开文件时创建的输入流。
  InputFileStream? _input;

  EpubMeta? _meta;

  /// 是否已经打开过一本书
  bool get isOpen => _archive != null && _meta != null;

  /// 已解析出的结构。
  EpubMeta get meta {
    final m = _meta;
    if (m == null) {
      throw StateError('还没调用 open()，没有元信息可读');
    }
    return m;
  }

  // 打开

  /// 打开一个 epub 文件，解析出结构。
  Future<EpubMeta> open(String filePath) async {
    // 同一个 parser 被复用（比如「打开另一本书」）时，先把上一本关掉，否则文件句柄会一直漏，Android 上几百次之后就是 "Too many open files"。
    close();

    final input = InputFileStream(filePath);
    try {
      final archive = ZipDecoder().decodeStream(input);
      _input = input;
      _archive = archive;

      final result = _parseStructure(archive);

      // 加密检查放在结构解析之后：只有先知道 spine 是谁，才能判断加密的到底是「正文」还是「只是字体」。
      final encrypted = _readEncryptedPaths(archive);
      if (encrypted.isNotEmpty) {
        final encryptedSpine = result.spine.where(
          (item) => encrypted.contains(item.href),
        );
        if (encryptedSpine.isNotEmpty) {
          throw StateError(
            '这本书的正文被加密（DRM）了，暂时无法打开：'
            '${encryptedSpine.first.href}',
          );
        }
      }

      _meta = EpubMeta(
        opfPath: result.opfPath,
        opfDir: result.opfDir,
        title: result.title,
        author: result.author,
        epubVersion: result.epubVersion,
        manifest: result.manifest,
        manifestProperties: result.manifestProperties,
        spine: result.spine,
        toc: result.toc,
        direction: result.direction,
        hasEncryption: encrypted.isNotEmpty,
      );
      return _meta!;
    } catch (e) {
      // 失败时必须把流关掉：这个分支里 archive 不会被任何对象持有，不关就是纯泄漏。
      try {
        await input.close();
      } catch (_) {
        // 关不掉也无所谓，原始异常更重要
      }
      _input = null;
      _archive = null;
      _meta = null;
      rethrow;
    }
  }

  // 读内容

  /// 读 zip 内任意一个文件的原始字节（图片、CSS、字体都走这里）。
  List<int>? readBytes(String zipPath) {
    final archive = _archive;
    if (archive == null) return null;

    final file = archive.findFile(zipPath);
    if (file == null) return null;

    // archive 4.x 的 `content` 是 Uint8List（拿不到时返回空数组），但目录条目同样是空数组，所以这里再用 length 兜一层。
    final bytes = file.content;
    if (bytes.isEmpty) return null;
    return bytes;
  }

  /// 读 zip 内任意一个文本文件（UTF-8）。
  String? readText(String zipPath) {
    final bytes = readBytes(zipPath);
    if (bytes == null) return null;
    return _decodeUtf8(bytes);
  }

  /// 读一章的正文（XHTML 文本）。
  String readChapterText(int index) {
    final items = meta.spine;
    if (index < 0 || index >= items.length) {
      throw RangeError('章节下标越界：$index（共 ${items.length} 章）');
    }

    final path = items[index].href;
    final bytes = readBytes(path);
    if (bytes == null) {
      throw StateError('zip 里找不到这一章的文件：$path');
    }
    return _decodeUtf8(bytes);
  }

  /// 释放内存与文件句柄。
  void close() {
    _archive = null;
    _meta = null;

    final input = _input;
    _input = null;
    if (input != null) {
      try {
        // archive 4.x 的 Archive 没有统一的 close()，但输入流有。
        input.closeSync();
      } catch (_) {
        // 已经关了 / 平台不支持，忽略
      }
    }
  }

  // 内部：OPF 定位

  /// 解析 container.xml → 拿到 OPF 路径。
  String _findOpfPath(Archive archive) {
    // 策略 1（唯一标准做法）：读 META-INF/container.xml
    final containerFile = archive.findFile('META-INF/container.xml');
    if (containerFile != null) {
      final containerXml = _decodeUtf8(containerFile.content);
      try {
        final doc = XmlDocument.parse(containerXml);
        // <rootfiles><rootfile full-path="OEBPS/content.opf" .../></rootfiles>
        final rootfile = doc.findAllElements('rootfile').firstOrNull;
        final fullPath = rootfile?.getAttribute('full-path');
        if (fullPath != null && fullPath.isNotEmpty) {
          return fullPath;
        }
      } on XmlException {
        // container.xml 坏了也别整本打不开，往下走降级策略
      }
    }

    // 策略 2：container.xml 缺失或没写 full-path —— 试几个常见位置。
    const commonPaths = [
      'content.opf',
      'OEBPS/content.opf',
      'OPS/content.opf',
      'EPUB/content.opf',
    ];
    for (final path in commonPaths) {
      if (archive.findFile(path) != null) return path;
    }

    // 策略 3：兜底 —— 遍历整个 zip，找第一个 .opf
    for (final file in archive.files) {
      if (file.name.toLowerCase().endsWith('.opf')) return file.name;
    }

    throw StateError('这个 epub 里找不到 OPF 文件，文件可能损坏或加密了');
  }

  // 内部：OPF 解析

  EpubMeta _parseStructure(Archive archive) {
    // 1. 找到 OPF
    final opfPath = _findOpfPath(archive);
    final opfFile = archive.findFile(opfPath);
    if (opfFile == null) {
      throw StateError('container.xml 指向的 OPF 不存在：$opfPath');
    }

    // OPF 所在目录。
    final opfDir = opfPath.contains('/')
        ? opfPath.substring(0, opfPath.lastIndexOf('/'))
        : '';

    // 2. 解析 OPF
    final doc = XmlDocument.parse(_decodeUtf8(opfFile.content));
    final package = doc.rootElement; // <package version="3.0" ...>
    final version = package.getAttribute('version') ?? '3.0';

    final metadata = package.findElements('metadata').firstOrNull;
    final manifestEl = package.findElements('manifest').firstOrNull;
    final spineEl = package.findElements('spine').firstOrNull;

    if (manifestEl == null) throw StateError('OPF 里没有 <manifest>，文件已损坏');
    if (spineEl == null) throw StateError('OPF 里没有 <spine>，无法确定阅读顺序');

    // 3. manifest：id -> zip 内全路径 ---------- 在边界处把数据规范化：href 一次性拼好，后面所有地方都直接用全路径，不用再记着「这是相对 OPF 的」。
    final manifest = <String, String>{};
    final mediaTypes = <String, String>{};
    final manifestProperties = <String, String>{};
    for (final item in manifestEl.findElements('item')) {
      final id = item.getAttribute('id');
      final href = item.getAttribute('href');
      if (id == null || href == null) continue;
      manifest[id] = resolveHref(opfDir, href);
      mediaTypes[id] = item.getAttribute('media-type') ?? '';
      // NAV 的唯一线索就是 properties 里含完整单词 "nav"。
      manifestProperties[id] = item.getAttribute('properties') ?? '';
    }

    // 4. spine：阅读顺序 ---------- page-progression-direction="rtl" 是竖排/日漫，翻页方向要反过来。
    final directionAttr =
        spineEl.getAttribute('page-progression-direction') ?? 'ltr';
    final direction = directionAttr.toLowerCase() == 'rtl' ? 1 : 0;

    final spine = <SpineItem>[];
    for (final itemref in spineEl.findElements('itemref')) {
      final idref = itemref.getAttribute('idref');
      if (idref == null) continue;

      final href = manifest[idref];
      if (href == null) {
        // 真实的书里确实会出现 spine 指向了 manifest 里不存在的 id。
        continue;
      }

      final linearAttr = itemref.getAttribute('linear');
      spine.add(
        SpineItem(
          // 用当前长度而不是循环变量：跳过的脏数据不会造成编号断档。
          index: spine.length,
          href: href,
          idref: idref,
          mediaType: mediaTypes[idref] ?? '',
          linear: linearAttr == null || linearAttr.toLowerCase() != 'no',
        ),
      );
    }

    if (spine.isEmpty) throw StateError('spine 是空的，这本书没有可读的正文');

    // 5. 目录：NAV → NCX → spine 兜底
    final toc = _parseToc(
      archive: archive,
      manifest: manifest,
      manifestProperties: manifestProperties,
      spine: spine,
      spineEl: spineEl,
    );

    // 6. 元信息
    final title = metadata == null ? '' : (_localText(metadata, 'title') ?? '');
    final author = metadata == null
        ? ''
        : (_localText(metadata, 'creator') ?? '');

    return EpubMeta(
      opfPath: opfPath,
      opfDir: opfDir,
      title: title,
      author: author,
      epubVersion: version,
      manifest: manifest,
      manifestProperties: manifestProperties,
      spine: spine,
      toc: toc,
      direction: direction,
    );
  }

  /// 目录三级降级：NAV → NCX → 用 linear spine 编假目录。
  List<TocItem> _parseToc({
    required Archive archive,
    required Map<String, String> manifest,
    required Map<String, String> manifestProperties,
    required List<SpineItem> spine,
    required XmlElement spineEl,
  }) {
    // ① 找 NAV：manifest 里 properties 含完整单词 "nav" 的那一项
    String? navHref;
    for (final entry in manifest.entries) {
      if (_containsWholeWord(manifestProperties[entry.key], 'nav')) {
        navHref = entry.value;
        break; // 规范只允许一个 nav，现实里有多个时取第一个
      }
    }

    // ② 找 NCX：<spine toc="ncx-id"> → manifest 里查这个 id
    String? ncxHref;
    final ncxId = spineEl.getAttribute('toc');
    if (ncxId != null && manifest.containsKey(ncxId)) {
      ncxHref = manifest[ncxId];
    }
    // 兼容：有些书没写 spine@toc，但 manifest 里确实有一个 .ncx
    if (ncxHref == null) {
      for (final entry in manifest.entries) {
        if (entry.value.toLowerCase().endsWith('.ncx')) {
          ncxHref = entry.value;
          break;
        }
      }
    }

    // ③ 先 NAV 后 NCX
    var toc = TocParser.parseFromZip(
      navHref: navHref,
      ncxHref: ncxHref,
      readText: (path) {
        final file = archive.findFile(path);
        if (file == null) return null;
        return _decodeUtf8(file.content);
      },
    );

    // ④ 第 3 级兜底：不能让用户面对一个空目录
    if (toc.isEmpty) {
      toc = TocParser.fromSpine(
        spine.where((item) => item.linear).map((item) => item.href).toList(),
      );
    }
    return toc;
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

  // 内部：加密检测

  /// 读出 `META-INF/encryption.xml` 里被加密的资源路径（zip 内全路径）。
  Set<String> _readEncryptedPaths(Archive archive) {
    final file = archive.findFile('META-INF/encryption.xml');
    if (file == null) return const {};

    try {
      final doc = XmlDocument.parse(_decodeUtf8(file.content));
      // 结构形如：<EncryptedData> <CipherData><CipherReference URI="OEBPS/Text/ch1.xhtml"/></CipherData> </EncryptedData>
      return doc
          .findAllElements('CipherReference')
          .map((e) => e.getAttribute('URI'))
          .whereType<String>()
          .map(Uri.decodeFull)
          .toSet();
    } on XmlException {
      // 文件坏了：当作「没有加密信息」，让用户至少能试一次
      return const {};
    }
  }

  // 内部：工具

  /// 把 XHTML/OPF 里的相对 href 拼成 zip 内全路径。
  static String resolveHref(String baseDir, String href) =>
      resolveEpubHref(baseDir, href);

  /// 取元素时忽略命名空间前缀。
  static String? _localText(XmlElement parent, String localName) {
    for (final el in parent.descendantElements) {
      if (el.localName != localName) continue;
      final text = el.innerText.trim();
      if (text.isNotEmpty) return text;
    }
    return null;
  }

  /// 把 zip 里的一项按 UTF-8 解成字符串。
  static String _decodeUtf8(List<int> bytes) {
    final text = utf8.decode(bytes, allowMalformed: true);
    // 有些文件带 BOM（\uFEFF），XML 解析器会把它当成「根元素前的文本」报错
    return text.startsWith('\uFEFF') ? text.substring(1) : text;
  }
}
