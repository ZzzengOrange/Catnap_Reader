import 'dart:typed_data';

import 'package:fpdart/fpdart.dart'; // Either：要么失败，要么拿到数据
import 'package:path/path.dart' as p;

import '../../../../rust/api/epub.dart' as rust_epub;

/// 把「Rust 的按需解压」包装成 Dart 侧的服务。
class EpubStreamService {
  /// 当前已经 load 进 Rust 缓存的书（绝对路径）
  String? _currentBookPath;

  /// 正在打开的书 + 那个 Future，用来做"未来合并"（future coalescing）
  String? _pendingBookPath;
  Future<void>? _openBookFuture;

  String? get currentBookPath => _currentBookPath;

  /// 统一的「打开这本书」，幂等且并发安全。
  Future<void> openBook(String epubPath) {
    // 已经是当前书 → 什么都不做
    if (_currentBookPath == epubPath) {
      return Future.value();
    }

    // 正在打开同一本书 → 复用那个 Future，不要重复发起 FFI
    if (_pendingBookPath == epubPath && _openBookFuture != null) {
      return _openBookFuture!;
    }

    _pendingBookPath = epubPath;
    _openBookFuture = _doOpenBook(epubPath);
    return _openBookFuture!;
  }

  Future<void> _doOpenBook(String epubPath) async {
    final previous = _currentBookPath;
    if (previous != null && previous != epubPath) {
      try {
        await rust_epub.closeEpub(epubPath: previous);
      } catch (_) {
        // 关不掉也不该影响打开新书
      }
      _currentBookPath = null;
    }

    try {
      // 第 1 次 FFI 调用：只解析 ZIP 中央目录（毫秒级，不解压）
      await rust_epub.loadEpub(epubPath: epubPath);
      _currentBookPath = epubPath;
    } catch (e) {
      _currentBookPath = null; // 打开失败要回滚状态，否则后续调用会以为书好了
      rethrow;
    } finally {
      if (_pendingBookPath == epubPath) {
        _pendingBookPath = null;
        _openBookFuture = null;
      }
    }
  }

  /// 读 EPUB 里的一个文件（按需解压）。
  Future<Either<String, Uint8List>> readFileFromEpub({
    required String targetFilePath,
    String? epubPath,
  }) async {
    // 请求的是另一本书 → 先切书
    if (epubPath != null && epubPath != _currentBookPath) {
      try {
        await openBook(epubPath);
      } catch (e) {
        return left('Failed to open book: $e');
      }
    }

    if (_currentBookPath == null) {
      return left('No book is currently loaded');
    }

    try {
      // 第 2 次 FFI 调用：解压并返回单个条目 Rust 返回 null 表示"这个 EPUB 里没有这个条目"
      final data = await rust_epub.readEpubFile(
        epubPath: _currentBookPath!,
        filePath: targetFilePath,
      );
      if (data == null) {
        return left('File not found: $targetFilePath');
      }
      return right(data);
    } catch (e) {
      return left('Read error: $e');
    }
  }

  /// 关书，释放 Rust 侧的中央目录索引。
  void dispose() {
    if (_currentBookPath != null) {
      // 第 3 次 FFI 调用
      rust_epub.closeEpub(epubPath: _currentBookPath!).ignore();
      _currentBookPath = null;
      _pendingBookPath = null;
      _openBookFuture = null;
    }
  }

  /// 按扩展名推断 MIME —— WebView 靠这个决定怎么渲染。
  String getMimeType(String filePath) {
    final ext = p.extension(filePath).toLowerCase().replaceAll('.', '');
    return _mimeTypeMap[ext] ?? 'application/octet-stream';
  }

  static const _mimeTypeMap = {
    'html': 'text/html',
    'htm': 'text/html',
    'xhtml': 'application/xhtml+xml',
    'xml': 'application/xml',
    'css': 'text/css',
    'jpg': 'image/jpeg',
    'jpeg': 'image/jpeg',
    'png': 'image/png',
    'gif': 'image/gif',
    'svg': 'image/svg+xml',
    'webp': 'image/webp',
    'ttf': 'font/ttf',
    'otf': 'font/otf',
    'woff': 'font/woff',
    'woff2': 'font/woff2',
    'js': 'application/javascript',
  };
}
