part of '../reader_screen.dart';

/// 负责脚注弹窗的插入与移除。
mixin _FootnoteMixin on ConsumerState<ReaderScreen> {
  OverlayEntry? _footnoteEntry;

  /// 当前弹窗的 key（每次打开都新建一个）。
  GlobalKey<FootnotePopupOverlayState>? _footnoteKey;

  // 由 _ReaderScreenState 提供 ──────────────────────────────────── 的资源拦截器（脚注里的图片要复用它取字节）。
  EpubWebViewHandler get footnoteHandler;

  /// 当前阅读主题（纸色 / 墨色 / 字号倍数）。
  ReaderThemePayload get footnoteTheme;

  /// 书在磁盘上的绝对路径 + hash（取图片要用）。
  String get footnoteEpubPath;
  String get footnoteFileHash;

  /// 把 WebView 视口坐标换算成 Overlay（屏幕）坐标。
  Rect toOverlayRect(Rect viewportRect);

  /// 当前是否有弹窗开着。
  bool get footnoteOverlayOpen => _footnoteEntry != null;

  /// 打开脚注弹窗。
  void handleFootnoteTap(String innerHtml, Rect viewportRect, String baseUrl) {
    if (!mounted) return;

    // ① 先同步摘掉可能已经开着的弹窗（不播动画）。
    _removeFootnoteImmediately();

    final anchorRect = toOverlayRect(viewportRect);
    final surface = readerColorFromHex(footnoteTheme.surfaceColor);
    final ink = readerColorFromHex(
      footnoteTheme.textColor,
      fallback: kReaderInkColor,
    );

    final overlay = Overlay.maybeOf(context);
    if (overlay == null) {
      debugPrint('[footnote] 找不到 Overlay，放弃弹窗');
      return;
    }

    final key = GlobalKey<FootnotePopupOverlayState>();
    final entry = OverlayEntry(
      builder: (_) => FootnotePopupOverlay(
        key: key,
        anchorRect: anchorRect,
        rawHtml: innerHtml,
        onDismiss: () => unawaited(removeFootnoteOverlay()),
        surfaceColor: surface,
        textColor: ink,
        zoom: footnoteTheme.zoom,
        baseUrl: Uri.tryParse(baseUrl),
        epubPath: footnoteEpubPath,
        fileHash: footnoteFileHash,
        webViewHandler: footnoteHandler,
      ),
    );

    _footnoteEntry = entry;
    _footnoteKey = key;
    overlay.insert(entry);
  }

  /// 关闭脚注弹窗（点空白处走这里，会播一遍反向动画）。
  Future<void> removeFootnoteOverlay({bool animate = true}) async {
    final entry = _footnoteEntry;
    final key = _footnoteKey;
    if (entry == null) return;

    _footnoteEntry = null;
    _footnoteKey = null;

    if (animate && mounted) {
      try {
        await key?.currentState?.playReverseAnimation();
      } catch (e) {
        debugPrint('[footnote] 关闭动画失败（直接移除）：$e');
      }
    }

    // entry.mounted 是官方提供的判据：强制移除过一次之后不能再 remove
    if (entry.mounted) entry.remove();
  }

  /// 同步移除（不播动画、不 setState）。
  void _removeFootnoteImmediately() {
    final entry = _footnoteEntry;
    _footnoteEntry = null;
    _footnoteKey = null;
    if (entry != null && entry.mounted) entry.remove();
  }

  /// dispose 里用：弹窗还开着就同步移除。
  void disposeFootnoteOverlay() => _removeFootnoteImmediately();
}
