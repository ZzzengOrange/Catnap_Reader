import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:fpdart/fpdart.dart';

import 'epub_url.dart';
import 'services/epub_stream_service.dart';

/// 拦截 WebView 对虚拟域名的请求，把压缩包里的文件「流」给它。
class EpubWebViewHandler {
  final EpubStreamService streamService;

  /// 虚拟域名与协议。唯一定义在 [EpubUrl]，这里保留别名以免改动既有调用点。
  static const String virtualDomain = EpubUrl.host;
  static const String virtualScheme = EpubUrl.scheme;

  /// 告诉浏览器：这些静态资源可以长期缓存，别反复问
  static const _headers = {'Cache-Control': 'public, max-age=31536000'};

  EpubWebViewHandler({required this.streamService});

  // 两条路：常规 scheme / 自定义 scheme

  /// 给 WebView 当 shouldInterceptRequest 用（http/file 等常规 scheme 走这里）
  Future<WebResourceResponse?> handleRequest({
    required String epubPath,
    required String fileHash,
    required WebUri requestUrl,
  }) async {
    try {
      final result = await _readFileFromEpub(epubPath, fileHash, requestUrl);
      if (result.isLeft()) {
        return WebResourceResponse(
          statusCode: 404,
          reasonPhrase: 'Not Found',
          data: Uint8List.fromList('File not found'.codeUnits),
        );
      }
      final (data, mimeType) = result.getRight().toNullable()!;
      return WebResourceResponse(
        contentType: mimeType,
        statusCode: 200,
        reasonPhrase: 'OK',
        data: data,
        headers: _headers,
      );
    } catch (e) {
      return WebResourceResponse(
        statusCode: 500,
        reasonPhrase: 'Internal Server Error',
        data: Uint8List.fromList('Error: $e'.codeUnits),
      );
    }
  }

  /// 给 WebView 当 onLoadResourceWithCustomScheme 用（自定义 scheme 走这里） 注意：CustomSchemeResponse 没有 statusCode / reasonPhrase，返回的就是「内容本身」。
  Future<CustomSchemeResponse?> handleRequestWithCustomScheme({
    required String epubPath,
    required String fileHash,
    required WebUri requestUrl,
  }) async {
    try {
      final result = await _readFileFromEpub(epubPath, fileHash, requestUrl);
      if (result.isLeft()) {
        final msg = result.getLeft().toNullable()!;
        return CustomSchemeResponse(
          contentType: 'text/plain',
          data: Uint8List.fromList(msg.codeUnits),
        );
      }
      final (data, mimeType) = result.getRight().toNullable()!;
      return CustomSchemeResponse(contentType: mimeType, data: data);
    } catch (e) {
      return CustomSchemeResponse(
        contentType: 'text/plain',
        data: Uint8List.fromList('Error reading file: $e'.codeUnits),
      );
    }
  }

  // 核心：URL → 哪个文件 → 去 Rust 读

  /// URL：epub://localhost/book/{fileHash}/OEBPS/Images/1.jpg ^^^^^^^^^^ ^^^^^^^^^^^^^^^^^^^^^ 校验用 真正要读的路径
  Future<Either<String, (Uint8List, String)>> _readFileFromEpub(
    String epubPath,
    String fileHash,
    WebUri requestUrl,
  ) async {
    final relativePath = EpubUrl.relativePathOf(requestUrl, fileHash);
    if (relativePath == null) {
      return left('Invalid file hash');
    }

    // 去掉锚点：xxx.xhtml#note1 → xxx.xhtml
    final fileRelativePath = relativePath.split('#')[0];

    debugPrint('EPUB 请求：$fileRelativePath');

    final result = await streamService.readFileFromEpub(
      epubPath: epubPath,
      targetFilePath: fileRelativePath,
    );

    if (result.isLeft()) {
      return left(result.getLeft().toNullable() ?? 'Error reading file');
    }
    final data = result.getRight().toNullable()!;
    final mimeType = streamService.getMimeType(fileRelativePath);
    return right((data, mimeType));
  }

  // URL 生成 —— 实现全部委托 EpubUrl，本类只做「WebView 适配层」的薄包装。

  /// 章节的基准 URL（`epub://localhost/book/index.html`）。
  static String getBaseUrl() => EpubUrl.baseUrl();

  /// 生成某个文件的完整 URL。
  static String getFileUrl(String fileHash, String path, {String? anchor}) =>
      EpubUrl.fileUrl(fileHash, path, anchor: anchor);

  /// 这个请求是不是「要 EPUB 里的文件」 只放行 `/book/` 开头，其他 `epub://` 请求（比如将来的字体）走别的分支，权限更清晰。
  static bool isEpubRequest(WebUri requestUrl) =>
      EpubUrl.isBookRequest(requestUrl);
}
