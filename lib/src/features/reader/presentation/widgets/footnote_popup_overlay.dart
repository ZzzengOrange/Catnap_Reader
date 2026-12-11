import 'dart:typed_data';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/painting.dart' as painting;
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';

import '../../data/epub_webview_handler.dart';

/// 脚注弹窗。
class FootnotePopupOverlay extends StatefulWidget {
  /// 锚点矩形，已经换算成 Overlay 坐标（屏幕坐标）。
  final Rect anchorRect;

  /// 脚注 HTML 片段（JS 提取的 outerHTML）。
  final String rawHtml;

  /// 点空白处关闭。
  final VoidCallback onDismiss;

  /// 纸色 / 墨色（来自阅读主题，不是 App 主题）。
  final Color surfaceColor;
  final Color textColor;

  /// 字号倍数，和正文保持一致。
  final double zoom;

  /// 当前章节文档的 baseURI，用来解析脚注里的相对图片路径。
  final Uri? baseUrl;

  /// 书的绝对路径 + hash：取图片字节时要用。
  final String epubPath;
  final String fileHash;

  final EpubWebViewHandler webViewHandler;

  const FootnotePopupOverlay({
    super.key,
    required this.anchorRect,
    required this.rawHtml,
    required this.onDismiss,
    required this.surfaceColor,
    required this.textColor,
    required this.zoom,
    required this.baseUrl,
    required this.epubPath,
    required this.fileHash,
    required this.webViewHandler,
  });

  @override
  State<FootnotePopupOverlay> createState() => FootnotePopupOverlayState();
}

class FootnotePopupOverlayState extends State<FootnotePopupOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 180),
  );

  late Animation<Offset> _slide;

  /// true = 从左侧滑入（锚点在屏幕左半边）。
  bool _slideFromLeft = true;

  @override
  void initState() {
    super.initState();
    // initState 里不能读 MediaQuery（此时还依赖不到 InheritedWidget），方向和动画都放到 didChangeDependencies 里算。
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final width = MediaQuery.sizeOf(context).width;
    _slideFromLeft = widget.anchorRect.center.dx < width / 2;
    _slide = Tween<Offset>(
      begin: Offset(_slideFromLeft ? -1.0 : 1.0, 0.0),
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic));

    if (!_controller.isAnimating && !_controller.isCompleted) {
      _controller.forward();
    }
  }

  /// 关闭前反向播一遍进场动画，让消失不突兀。
  Future<void> playReverseAnimation() async {
    if (_controller.isCompleted || _controller.isAnimating) {
      await _controller.reverse();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// 从虚拟协议里取出脚注内嵌图片的字节。
  Future<Uint8List> _fetchEpubImageBytes(String src) async {
    final uri = widget.baseUrl?.resolve(src) ?? Uri.tryParse(src);
    if (uri == null) return Uint8List(0);

    final response = await widget.webViewHandler.handleRequest(
      epubPath: widget.epubPath,
      fileHash: widget.fileHash,
      requestUrl: WebUri(uri.toString()),
    );
    final data = response?.data;
    if (data == null || data.isEmpty) return Uint8List(0);

    // 先解一次码把尺寸塞进缓存，真正渲染时就不会「先 0 高再跳一下」。
    try {
      final image = await painting.decodeImageFromList(data);
      image.dispose();
      if (mounted) await precacheImage(MemoryImage(data), context);
    } catch (e) {
      debugPrint('[footnote] 图片解码失败（仍然尝试渲染）：$e');
    }
    return data;
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final safe = MediaQuery.paddingOf(context);

    // 锚点下方 / 上方各剩多少可用空间
    final spaceBelow = screen.height - widget.anchorRect.bottom - safe.bottom;
    final spaceAbove = widget.anchorRect.top - safe.top;
    final showBelow = spaceBelow >= spaceAbove;

    // 高度限制在 [96, 屏高 40%]：太矮显示不下，太高会盖住整页
    final maxHeight = (showBelow ? spaceBelow : spaceAbove - 24).clamp(
      96.0,
      screen.height * 0.4,
    );

    // 哨兵用可空 double：Positioned 同时拿到 top 和 bottom 会把高度拉满
    final double? top = showBelow ? widget.anchorRect.bottom + 6 : null;
    final double? bottom = showBelow
        ? null
        : (screen.height - widget.anchorRect.top) + 6;

    // 贴边的一侧不要圆角，视觉上像「从边上长出来」
    final radius = BorderRadius.horizontal(
      left: _slideFromLeft ? Radius.zero : const Radius.circular(4),
      right: _slideFromLeft ? const Radius.circular(4) : Radius.zero,
    );

    final accent = Theme.of(context).colorScheme.primary;
    final border = widget.textColor.withValues(alpha: 0.18);

    return Positioned.fill(
      child: Stack(
        children: [
          // ① 全屏透明层：点一下即关。
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onDismiss,
              child: const ColoredBox(color: Colors.transparent),
            ),
          ),

          // ② 卡片
          Positioned(
            top: top,
            bottom: bottom,
            left: _slideFromLeft ? 0 : null,
            right: _slideFromLeft ? null : 0,
            child: SlideTransition(
              position: _slide,
              child: GestureDetector(
                // 吞掉卡片内部的点击，避免「想选中文字却把弹窗关了」
                onTap: () {},
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: radius,
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.18),
                        blurRadius: 16,
                        // 阴影方向和滑入方向一致
                        offset: Offset(_slideFromLeft ? 4 : -4, 6),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    // BackdropFilter 必须被 clip 包住，否则模糊会溢出卡片边界
                    borderRadius: radius,
                    child: BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                      child: Container(
                        constraints: BoxConstraints(
                          minWidth: 150,
                          maxWidth: screen.width * 0.8,
                          maxHeight: maxHeight,
                        ),
                        decoration: BoxDecoration(
                          color: widget.surfaceColor.withValues(alpha: 0.86),
                          border: Border(
                            // 贴边的一侧画一条主色竖线，像「批注标记」
                            left: _slideFromLeft
                                ? BorderSide.none
                                : BorderSide(color: accent, width: 4),
                            right: _slideFromLeft
                                ? BorderSide(color: accent, width: 4)
                                : BorderSide.none,
                            top: BorderSide(color: border),
                            bottom: BorderSide(color: border),
                          ),
                        ),
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
                          child: _buildHtml(context),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHtml(BuildContext context) {
    // 脚注字号比正文小一档，再乘用户的字号倍数
    final baseFont = (kFootnoteBaseFontSize * widget.zoom).clamp(10.0, 32.0);

    return HtmlWidget(
      widget.rawHtml,
      baseUrl: widget.baseUrl,
      renderMode: RenderMode.column,
      textStyle: TextStyle(
        color: widget.textColor,
        fontSize: baseFont,
        height: 1.6,
      ),
      // 脚注里再套链接没有意义，全部吞掉
      onTapUrl: (url) async => true,
      onErrorBuilder: (context, element, error) => Text(
        '这条脚注渲染失败了',
        style: TextStyle(color: widget.textColor, fontSize: baseFont),
      ),
      // 图片自己从 EPUB 里取（默认实现会发 http 请求 → 碎图）
      customWidgetBuilder: (element) {
        if (element.localName != 'img') return null;
        final src = element.attributes['src'];
        if (src == null || src.isEmpty) return null;

        return FutureBuilder<Uint8List>(
          future: _fetchEpubImageBytes(src),
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const SizedBox(
                width: 40,
                height: 40,
                child: Center(
                  child: SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              );
            }
            final data = snapshot.data;
            if (data != null && data.isNotEmpty) {
              return Image.memory(data, fit: BoxFit.contain);
            }
            return Icon(
              Icons.broken_image_outlined,
              size: 20,
              color: widget.textColor.withValues(alpha: 0.4),
            );
          },
        );
      },
      // HtmlWidget 不继承外部 CSS 的层级，字号要按标签自己算
      customStylesBuilder: (element) {
        final tag = (element.localName ?? '').toLowerCase();
        final styles = <String, String>{
          'font-size': '${_fontSizeForTag(tag, baseFont)}px',
        };
        if (tag == 'a') {
          styles['text-decoration'] = 'none';
          styles['color'] = _hexOf(accent);
        }
        if (tag == 'p') styles['margin'] = '0 0 6px 0';
        if (tag == 'ol' || tag == 'ul') {
          styles['padding-left'] = '18px';
          styles['margin'] = '0';
        }
        return styles;
      },
    );
  }

  Color get accent => Theme.of(context).colorScheme.primary;

  static String _hexOf(Color color) {
    final value = color.toARGB32();
    return '#${(value & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
  }

  static double _fontSizeForTag(String tag, double base) {
    switch (tag) {
      case 'h1':
        return base + 6;
      case 'h2':
        return base + 4;
      case 'h3':
        return base + 2;
      case 'small':
      case 'sub':
      case 'sup':
      case 'figcaption':
        return base - 2 > 8 ? base - 2 : base * 0.8;
      case 'rt':
        return base * 0.5;
      default:
        return base;
    }
  }
}

/// 脚注正文的基准字号（再乘用户 zoom）。
const double kFootnoteBaseFontSize = 14;
