/// EPUB 虚拟 URL 的唯一 codec。
///
/// 全仓只允许本文件出现 `epub://` 字面量；其他位置一律委托本类，
/// 避免「生成端」与「解析端」各写一份规则后悄悄漂移。
///
/// 刻意**不 import flutter**：本文件是纯 Dart，可以用 `dart run` 直接验证
/// （见 `tool/verify_epub_url.dart`），在不依赖 flutter_tester 的前提下守住格式。
///
/// URL 形状：
/// ```
///   epub://localhost/book/index.html              骨架页基准
///   epub://localhost/book/<fileHash>/<zip 内路径>  章节 / 资源
///   epub://localhost/book/<fileHash>/<zip 内路径>#anchor
/// ```
class EpubUrl {
  EpubUrl._();

  static const String scheme = 'epub';
  static const String host = 'localhost';

  /// `<host>/book/...` 里的那个 `book` 段，同时也是「是本书请求」的判据。
  static const String bookSegment = 'book';

  static const String indexFile = 'index.html';

  static const String _bookPrefix = '/$bookSegment/';

  /// 骨架页的基准 URL。必须与章节同 origin，否则 iframe 的 `contentDocument` 抛跨域。
  static String baseUrl() => '$scheme://$host$_bookPrefix$indexFile';

  /// 某个 zip 内文件的完整 URL（不带锚点时的形态）。
  static String chapterPath(String fileHash, String path) =>
      '$scheme://$host$_bookPrefix$fileHash/$path';

  /// 资源 / 文档基址。`anchor` 为空则不带 fragment。
  ///
  /// 注意 `Uri.encodeFull` 会编码空格等字符，但保留 `://`、`/`、`#` 等结构字符。
  static String fileUrl(String fileHash, String path, {String? anchor}) {
    final base = chapterPath(fileHash, path);
    final withAnchor = (anchor == null || anchor.isEmpty)
        ? base
        : '$base#$anchor';
    return Uri.encodeFull(withAnchor);
  }

  /// 导航用的章节 URL：锚点缺省补 `top`（与第 7 章以来的约定一致）。
  static String chapterUrl(
    String fileHash,
    String href, {
    String anchor = 'top',
  }) {
    final safeAnchor = anchor.isEmpty ? 'top' : anchor;
    return fileUrl(fileHash, href, anchor: safeAnchor);
  }

  /// 是不是「要取 EPUB 里的文件」。只放行 `/book/` 开头，其他 `epub://` 请求走别的分支。
  static bool isBookRequest(Uri uri) =>
      uri.scheme == scheme &&
      uri.host == host &&
      uri.path.startsWith(_bookPrefix);

  /// 是否是外部网络子资源（http/https）。
  ///
  /// Stage 4A-⑦：书内 XHTML 可能引用跟踪像素/远程字体，iframe 不执行脚本也挡不住
  /// 这类请求；拦截器用本方法判定后一律返回空响应，避免泄露阅读位置。
  static bool isExternalHttp(Uri uri) =>
      uri.scheme == 'http' || uri.scheme == 'https';

  /// 这个 URL 是否属于某本书。
  static bool belongsTo(Uri uri, String fileHash) =>
      uri.path.startsWith('$_bookPrefix$fileHash/');

  /// `epub://host/book/<fileHash>/` 之后的部分（URL 解码后），不属于本书时返回 null。
  ///
  /// 用 `decodeFull` 而非 `pathSegments`：文件名里的 `%2F` 应当还原成路径分隔符，
  /// 与 Rust 侧「zip 内全路径」的键保持一致。
  static String? relativePathOf(Uri uri, String fileHash) {
    if (!belongsTo(uri, fileHash)) return null;
    final prefix = '$_bookPrefix$fileHash/';
    return Uri.decodeFull(uri.path).substring(prefix.length);
  }

  /// 从完整 URL 字符串解析 zip 内相对路径；不是本书的 `epub://` URL 时返回 null。
  ///
  /// 与 [relativePathOf] 的差别：本方法走 `pathSegments`，逐段解码后重新拼接，
  /// 用于「书内链接 → spine 下标」的映射（兼容第 10 章以来的行为）。
  static String? relativePathFromBookUrl(String url, String fileHash) {
    if (!url.startsWith('$scheme://')) return null;
    final uri = Uri.tryParse(url);
    if (uri == null) return null;
    final segments = uri.pathSegments;
    if (segments.length < 3) return null;
    if (segments[0] != bookSegment || segments[1] != fileHash) return null;
    return segments.skip(2).join('/');
  }
}
