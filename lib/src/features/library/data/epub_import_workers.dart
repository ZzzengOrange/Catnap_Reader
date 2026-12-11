import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:xml/xml.dart';

/// 后台 isolate 的输入参数。
class ParseParams {
  final String filePath;
  final String? originalFileName;

  const ParseParams({
    required this.filePath,
    this.originalFileName,
  });
}

/// 后台 isolate 的输出结果。
class ParseResult {
  final String title;
  final String author;
  final String? description;
  final String opfRootPath;
  final String epubVersion;

  final int totalChapters;

  /// 封面在 ZIP 里的路径（相对 OPF 目录解析后的完整 ZIP 内路径），可为 null
  final String? coverHref;

  const ParseResult({
    required this.title,
    required this.author,
    this.description,
    required this.opfRootPath,
    required this.epubVersion,
    required this.totalChapters,
    this.coverHref,
  });
}

/// 跑在后台 isolate 里的静态方法集合。
class EpubImportWorkers {
  EpubImportWorkers._();

  // ① 算哈希

  /// 算文件的 SHA-256，并把结果从 hex 转成 Base62 字符串。
  static Future<String> calculateFileHash(String filePath) async {
    final file = File(filePath);

    // 流式读取：一本 200MB 的书不会一次性进内存。
    final digest = await sha256.bind(file.openRead()).first;

    // digest.toString() 得到 64 个 hex 字符，如 "a3f5...9c"
    final number = BigInt.parse(digest.toString(), radix: 16);

    return _toBase62(number);
  }

  // ② 解析 EPUB 元数据

  /// 从 EPUB（ZIP）里读出书名、作者、封面路径等。
  static Future<ParseResult> parseEpub(ParseParams params) async {
    final inputStream = InputFileStream(params.filePath);
    try {
      final archive = ZipDecoder().decodeStream(inputStream);

      // ① 拒绝加密 EPUB —— 它们读不了，早点告诉用户比后面莫名其妙的乱码好
      if (archive.findFile('META-INF/encryption.xml') != null) {
        throw const FormatException('这个 EPUB 是加密的，暂不支持');
      }

      // ② 找 OPF 文件的位置
      final opfPath = _findOpfPath(archive);
      final opfFile = archive.findFile(opfPath);
      if (opfFile == null) {
        throw FormatException('EPUB 结构异常：找不到 OPF 文件（$opfPath）');
      }

      // ③ 解析 OPF XML
      final opfContent = _decodeUtf8(opfFile.content as List<int>);
      final doc = XmlDocument.parse(opfContent);

      // ④ 元数据：都住在 <metadata> 里
      // 注意：真实 EPUB 的字段是 `dc:title`，`findAllElements('title')` 按限定名匹配会全部落空；
      // 这里按 localName 匹配，忽略命名空间前缀。
      final metadataEl = doc.findAllElements('metadata').firstOrNull;
      String? textOf(String localName) {
        final scope = metadataEl?.descendantElements ?? doc.descendantElements;
        for (final e in scope) {
          if (e.localName != localName) continue;
          final t = e.innerText.trim();
          if (t.isNotEmpty) return t;
        }
        return null;
      }

      final title = textOf('title') ??
          _titleFromFileName(params.originalFileName) ??
          '未命名书籍';
      final author = textOf('creator') ?? '未知作者';
      final description = textOf('description');

      // ⑤ EPUB 版本：<package version="3.0">
      final packageEl = doc.findAllElements('package').firstOrNull;
      final epubVersion = packageEl?.getAttribute('version') ?? '2.0';

      // ⑥ spine：书的「线性阅读顺序」。
      final spineEl = doc.findAllElements('spine').firstOrNull;
      final spineItemRefs = spineEl?.findAllElements('itemref').toList() ?? const [];
      final totalChapters = spineItemRefs.length;

      final manifestEl = doc.findAllElements('manifest').firstOrNull;
      final manifestItems = manifestEl?.findAllElements('item').toList() ?? const [];

      final opfDir = opfPath.contains('/')
          ? opfPath.substring(0, opfPath.lastIndexOf('/'))
          : '';

      // ⑧ 找封面：EPUB 3 看 properties="cover-image"，EPUB 2 看 <meta name="cover" content="封面item的id">
      String? coverHref;

      for (final item in manifestItems) {
        final props = item.getAttribute('properties') ?? '';
        if (props.split(' ').contains('cover-image')) {
          coverHref = item.getAttribute('href');
          break;
        }
      }

      if (coverHref == null) {
        final coverMetaId = doc
            .findAllElements('meta')
            .where((e) => e.getAttribute('name') == 'cover')
            .map((e) => e.getAttribute('content'))
            .firstOrNull;

        if (coverMetaId != null) {
          for (final item in manifestItems) {
            if (item.getAttribute('id') == coverMetaId) {
              coverHref = item.getAttribute('href');
              break;
            }
          }
        }
      }

      // ⑨ 把封面 href 解析成 ZIP 内的完整路径 （href 是相对 OPF 目录的，带 '../' 时要归一化）
      final resolvedCover = coverHref == null
          ? null
          : _resolveZipPath(opfDir, coverHref);

      return ParseResult(
        title: title,
        author: author,
        description: description,
        opfRootPath: opfPath,
        epubVersion: epubVersion,
        totalChapters: totalChapters,
        coverHref: resolvedCover,
      );
    } finally {
      // 必须关掉文件流，否则 Android 上会泄漏文件句柄
      inputStream.close();
    }
  }

  // ③ 内部工具

  /// 找 OPF 路径。
  static String _findOpfPath(Archive archive) {
    // 策略 1：标准做法 —— 读 META-INF/container.xml
    final containerFile = archive.findFile('META-INF/container.xml');
    if (containerFile != null) {
      try {
        final content = _decodeUtf8(containerFile.content as List<int>);
        final doc = XmlDocument.parse(content);
        final rootFile = doc.findAllElements('rootfile').firstOrNull;
        final fullPath = rootFile?.getAttribute('full-path');
        if (fullPath != null && fullPath.isNotEmpty) return fullPath;
      } catch (_) {
        // container.xml 坏了就往下走策略 2
      }
    }

    // 策略 2：常见位置
    for (final candidate in const [
      'content.opf',
      'OEBPS/content.opf',
      'OPS/content.opf',
      'EPUB/content.opf',
    ]) {
      if (archive.findFile(candidate) != null) return candidate;
    }

    // 策略 3：扫描所有 .opf
    for (final file in archive.files) {
      if (file.name.endsWith('.opf')) return file.name;
    }

    throw const FormatException('这个文件不是合法的 EPUB（找不到 OPF）');
  }

  /// 把「相对 OPF 目录的 href」解析成「ZIP 内的绝对路径」。
  static String _resolveZipPath(String opfDir, String href) {
    // href 可能带 anchor（chapter.xhtml#s1），去掉
    final cleanHref = href.split('#').first;

    final parts = <String>[];
    if (opfDir.isNotEmpty) {
      parts.addAll(opfDir.split('/'));
    }
    parts.addAll(cleanHref.split('/'));

    final stack = <String>[];
    for (final part in parts) {
      if (part.isEmpty || part == '.') continue;
      if (part == '..') {
        if (stack.isNotEmpty) stack.removeLast();
      } else {
        stack.add(part);
      }
    }
    return stack.join('/');
  }

  /// 从文件名猜书名（EPUB 里连 title 都没写时的兜底）
  static String? _titleFromFileName(String? fileName) {
    if (fileName == null || fileName.isEmpty) return null;
    // 去掉扩展名
    final dot = fileName.lastIndexOf('.');
    final base = dot > 0 ? fileName.substring(0, dot) : fileName;
    return base.trim().isEmpty ? null : base.trim();
  }

  /// UTF-8 解码。
  static String _decodeUtf8(List<int> bytes) {
    return utf8.decode(bytes);
  }

  // ④ Base62 编码

  /// 把 BigInt 转成 Base62 字符串。
  static String _toBase62(BigInt num) {
    if (num == BigInt.zero) return '0';

    const chars =
        '0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ';
    final base = BigInt.from(chars.length);
    final codeUnits = <int>[];

    // 反复「取余 → 除 62」，和把二进制转十进制的原理一模一样
    while (num > BigInt.zero) {
      final remainder = (num % base).toInt();
      codeUnits.add(chars.codeUnitAt(remainder));
      num = num ~/ base;
    }

    // 取余得到的是从低位到高位，所以要反一下
    return String.fromCharCodes(codeUnits.reversed);
  }
}