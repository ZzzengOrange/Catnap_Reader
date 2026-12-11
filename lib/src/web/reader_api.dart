import 'dart:convert';

import 'webview_bridge.dart';

/// 列间距（px）。
///
/// 分页模式下一次只显示一列，列与列之间的「间距」在视觉上并不存在，
/// 但会原样计入 `pageStep = safeWidth + columnGap`，让 scrollWidth 虚增
/// 约 40%（320 宽屏上 128/448）。因此取 0：翻页步长正好等于一屏宽度。
const int kColumnGap = 0;

/// Dart 侧的强类型镜像：对应 JS 里的 `window.readerApi`。
class ReaderApi {
  final WebViewBridge _bridge;

  ReaderApi(this._bridge);

  // 需要等结果（返回 token，调用方稍后 await）

  /// 跳到 [pageIndex] 页，先不等。
  Future<int> jumpToPageDeferred(int pageIndex) => _bridge.call(
    (t) => 'window.readerApi.jumpToPage($t, ${_jsNumber(pageIndex)})',
  );

  /// 让网页把当前状态（总页数 + 当前页 + 锚点）报上来，先不等。
  Future<int> reportStateDeferred() =>
      _bridge.call((t) => 'window.readerApi.reportState($t)');

  // 发出去并立刻等（用户交互路径）

  /// 跳到 [pageIndex] 页并等它真正完成（1000ms 超时）。
  Future<void> jumpToPage(int pageIndex) => _bridge.callAndWait(
    (t) => 'window.readerApi.jumpToPage($t, ${_jsNumber(pageIndex)})',
    1000,
  );

  /// 等当前帧渲染完成（翻页动画之前用）。
  Future<void> waitForRender() =>
      _bridge.callAndWait((t) => 'window.readerApi.waitForRender($t)', 1000);

  /// 让网页汇报状态并等它报完。
  Future<void> reportState() =>
      _bridge.callAndWait((t) => 'window.readerApi.reportState($t)', 1000);

  /// 恢复到章节内的百分比位置（0.0 ~ 1.0）。
  Future<void> restoreScrollPosition(double ratio) => _bridge.callAndWait(
    (t) =>
        'window.readerApi.restoreScrollPosition($t, ${_jsNumber(ratio.clamp(0.0, 1.0))})',
    1000,
  );

  /// 跳到章内锚点（目录跳转 / 正文内链用）。
  Future<void> scrollToAnchor(String anchor) => _bridge.callAndWait(
    (t) => 'window.readerApi.scrollToAnchor($t, ${jsonEncode(anchor)})',
    1000,
  );

  /// 取锚点元素附近的纯文本，给书签当摘录。
  Future<String?> extractExcerptAtAnchor(
    String anchorId, {
    int maxLength = 120,
  }) async {
    if (anchorId.isEmpty) return null;

    final raw = await _bridge.evaluateResult(
      'window.readerApi.extractExcerptAtAnchor('
      '${jsonEncode(anchorId)}, $maxLength)',
    );
    if (raw == null) return null;

    var text = raw is String ? raw : '$raw';
    // 有些平台/版本会把返回值再 JSON 编码一层（带外层引号）
    if (text.length >= 2 && text.startsWith('"') && text.endsWith('"')) {
      try {
        text = jsonDecode(text) as String;
      } catch (_) {
        // 不是合法 JSON 就按原样用，不抛
      }
    }

    text = text.trim();
    return text.isEmpty ? null : text;
  }

  /// 下发主题（纸色 / 文字色 / 字号）。
  Future<void> updateTheme(ReaderThemePayload theme) {
    final json = jsonEncode(theme.toJson());
    return _bridge.callAndWait(
      (t) => 'window.readerApi.updateTheme($t, $json)',
      10000,
    );
  }

  // 发后不管（fire-and-forget）

  /// 检查 (x, y) 有没有可交互元素。
  Future<void> checkTapElementAt(double x, double y) => _bridge.evaluate(
    'window.readerApi.checkTapElementAt(${_jsNumber(x)}, ${_jsNumber(y)})',
  );

  /// 同 [checkTapElementAt]，但要拿返回值：命中链接/图片时返回 true。
  ///
  /// 渲染层用它实现 `hitTestNonText`。取不到值（桥未就绪、内核异常）一律当 false，
  /// 让调用方退回「按左右分区翻页」的默认语义，而不是卡住一次点击。
  Future<bool> checkTapElementAtResult(double x, double y) async {
    final raw = await _bridge.evaluateResult(
      'window.readerApi.checkTapElementAt(${_jsNumber(x)}, ${_jsNumber(y)})',
    );
    if (raw is bool) return raw;
    if (raw is num) return raw != 0;
    if (raw is String) return raw.trim().toLowerCase() == 'true';
    return false;
  }

  /// 下发当前章节要监视的目录锚点。
  Future<void> setAnchors(List<String> anchors) =>
      _bridge.evaluate('window.readerApi.setAnchors(${jsonEncode(anchors)})');

  /// 调试：让 JS 打一条日志。
  Future<void> ping(String msg) => _bridge.callAndWait(
    (t) => 'window.readerApi.ping($t, ${jsonEncode(msg)})',
    1000,
  );

  /// 调试：让 JS 打印一组分页几何数字。
  Future<void> debugPagination() =>
      _bridge.evaluate('window.readerApi.debugPagination()');

  /// 调试：打印脚注索引（有条目 / 优先级 / 位置）。
  Future<void> debugInteraction() =>
      _bridge.evaluate('window.readerApi.debugInteraction()');

  // 内部

  /// 把数字变成合法的 JS 数字字面量。
  static String _jsNumber(num value) => jsonEncode(value.isFinite ? value : 0);
}

/// 下发给 JS 的主题 + 排版配置。
class ReaderThemePayload {
  /// 纸色，如 '#FBF8F3'
  final String surfaceColor;

  /// 文字色，如 '#2B2B2B'
  final String textColor;

  /// 字号（px），如 18。
  final double fontSize;

  /// 字号缩放倍数（0.6 ~ 2.0）。
  final double zoom;

  /// 一列的宽度（CSS px）。
  final double safeWidth;

  /// 一列的高度（CSS px）。
  final double safeHeight;

  /// 内容区上边距 / 左边距。
  final double padTop;
  final double padLeft;

  /// 列间距，必须和 CSS / JS 公式同一个值。
  final int columnGap;

  // 排版细节

  /// 行高倍数（1.2–2.4）
  final double lineHeight;

  /// 段间距（em）
  final double paragraphSpacing;

  /// 首行缩进（em）
  final double textIndent;

  /// 对齐方式：`justify` / `left`
  final String textAlign;

  /// 字体栈；
  final String fontFamily;

  const ReaderThemePayload({
    required this.surfaceColor,
    required this.textColor,
    required this.fontSize,
    this.zoom = 1.0,
    this.safeWidth = 0,
    this.safeHeight = 0,
    this.padTop = 0,
    this.padLeft = 0,
    this.columnGap = kColumnGap,
    this.lineHeight = 1.8,
    this.paragraphSpacing = 0.9,
    this.textIndent = 2.0,
    this.textAlign = 'justify',
    this.fontFamily = '',
  });

  ReaderThemePayload copyWith({
    String? surfaceColor,
    String? textColor,
    double? fontSize,
    double? zoom,
    double? safeWidth,
    double? safeHeight,
    double? padTop,
    double? padLeft,
    int? columnGap,
    double? lineHeight,
    double? paragraphSpacing,
    double? textIndent,
    String? textAlign,
    String? fontFamily,
  }) {
    return ReaderThemePayload(
      surfaceColor: surfaceColor ?? this.surfaceColor,
      textColor: textColor ?? this.textColor,
      fontSize: fontSize ?? this.fontSize,
      zoom: zoom ?? this.zoom,
      safeWidth: safeWidth ?? this.safeWidth,
      safeHeight: safeHeight ?? this.safeHeight,
      padTop: padTop ?? this.padTop,
      padLeft: padLeft ?? this.padLeft,
      columnGap: columnGap ?? this.columnGap,
      lineHeight: lineHeight ?? this.lineHeight,
      paragraphSpacing: paragraphSpacing ?? this.paragraphSpacing,
      textIndent: textIndent ?? this.textIndent,
      textAlign: textAlign ?? this.textAlign,
      fontFamily: fontFamily ?? this.fontFamily,
    );
  }

  Map<String, dynamic> toJson() => {
    'surfaceColor': surfaceColor,
    'textColor': textColor,
    'fontSize': fontSize,
    'zoom': zoom,
    'safeWidth': safeWidth,
    'safeHeight': safeHeight,
    'padTop': padTop,
    'padLeft': padLeft,
    'columnGap': columnGap,
    'lineHeight': lineHeight,
    'paragraphSpacing': paragraphSpacing,
    'textIndent': textIndent,
    'textAlign': textAlign,
    'fontFamily': fontFamily,
  };

  @override
  String toString() =>
      'ReaderThemePayload($surfaceColor, $textColor, ${fontSize}px ×$zoom, '
      'safe=${safeWidth}x$safeHeight, pad=($padTop,$padLeft), '
      'line=$lineHeight, para=$paragraphSpacing, indent=$textIndent, '
      'align=$textAlign, font=${fontFamily.isEmpty ? 'default' : fontFamily})';
}
