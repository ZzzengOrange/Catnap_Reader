part of '../reader_screen.dart';

/// 负责「点链接之后干什么」。
mixin _LinkHandlingMixin on ConsumerState<ReaderScreen> {
  // 由 _ReaderScreenState 提供
  BookSession? get linkSession;

  /// 跳到指定 spine 项（具体实现负责 anchor 解码与换章）。
  Future<void> openInternalLink(String url);

  /// 降级处理：按坐标当作普通点击（左/右翻页，中间呼出工具栏）。
  void handleTapZone(double x, double y);

  void showLinkToast(String message);

  /// 当前阅读主题（确认框要跟着夜间/护眼主题走，别闪眼睛）。
  ReaderThemePayload get linkTheme;

  ReaderSettings get _settings => ref.read(readerSettingsProvider);

  /// 这次点击要不要走「链接」语义。
  bool shouldHandleLinkTap(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return false;

    if (uri.scheme == EpubWebViewHandler.virtualScheme) {
      // 用户关掉了书内跳转 → 降级成普通点击
      if (!_settings.handleIntraLink) return false;
      return linkSession?.findSpineIndexByUrl(url) != null;
    }

    // http / https / tel / mailto 一律按外链策略
    return _settings.linkHandling != ReaderLinkHandling.never;
  }

  /// 处理一次链接点击。
  Future<void> handleLinkTap(String url, double x, double y) async {
    if (url.startsWith('${EpubWebViewHandler.virtualScheme}://')) {
      await openInternalLink(url);
      return;
    }

    final handling = _settings.linkHandling;
    if (handling == ReaderLinkHandling.never) {
      // 正常路径不会走到这里（shouldHandleLinkTap 已经返回 false）。
      handleTapZone(x, y);
      return;
    }

    final uri = Uri.tryParse(url);
    if (uri == null) {
      showLinkToast('这个链接打不开');
      return;
    }

    if (!await UrlLauncher.canLaunch(uri)) {
      showLinkToast('没有应用能打开这个链接');
      return;
    }

    if (handling == ReaderLinkHandling.always) {
      await UrlLauncher.launch(uri);
      return;
    }

    // ask：用阅读主题渲染确认框，避免突然弹出一个亮白对话框把眼睛闪到
    if (!mounted || !context.mounted) return;
    final surface = readerColorFromHex(linkTheme.surfaceColor);
    final ink = readerColorFromHex(
      linkTheme.textColor,
      fallback: kReaderInkColor,
    );

    final shouldOpen =
        await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            backgroundColor: surface,
            title: Text('打开外部链接？', style: TextStyle(color: ink)),
            content: Text(
              '即将用浏览器打开：\n$url',
              style: TextStyle(color: ink.withValues(alpha: 0.8)),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('打开'),
              ),
            ],
          ),
        ) ??
        false;

    if (shouldOpen) await UrlLauncher.launch(uri);
  }
}
