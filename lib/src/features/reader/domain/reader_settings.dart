/// 阅读器的可调设置（纯 Dart，不 import Flutter）。
library;

import '../../../core/theme/contrast.dart';

/// 阅读器设置。
class ReaderSettings {
  /// 字号缩放倍数。
  final double zoom;

  /// 上下左右页边距（逻辑像素）。
  final double marginTop;
  final double marginBottom;
  final double marginLeft;
  final double marginRight;

  /// 主题下标，对应 [ReaderThemePreset.values] 的位置。
  ///
  /// 持久化的是下标，枚举顺序不能改。
  final int themeIndex;

  /// 外链（http/https）的处理方式。
  final ReaderLinkHandling linkHandling;

  /// 是否处理书内跳转（`epub://` 虚拟协议链接）。
  final bool handleIntraLink;

  /// 翻页动画风格。
  final ReaderPageAnimation pageAnimation;

  /// 音量上/下键是否翻页（仅 Android 生效）。
  final bool volumeKeyTurnsPage;

  /// 行高倍数（1.2–2.4）。
  final double lineHeight;

  /// 段间距（em，0–2.0）。
  final double paragraphSpacing;

  /// 首行缩进（em，0–4.0）。
  final double textIndent;

  /// 正文对齐方式。
  final ReaderTextAlign textAlign;

  /// 正文字体。
  final ReaderFontFamily fontFamily;

  const ReaderSettings({
    this.zoom = 1.0,
    this.marginTop = 24.0,
    this.marginBottom = 40.0,
    this.marginLeft = 20.0,
    this.marginRight = 20.0,
    this.themeIndex = 0,
    this.linkHandling = ReaderLinkHandling.ask,
    this.handleIntraLink = true,
    this.pageAnimation = ReaderPageAnimation.slide,
    this.volumeKeyTurnsPage = false,
    this.lineHeight = 1.8,
    this.paragraphSpacing = 0.9,
    this.textIndent = 2.0,
    this.textAlign = ReaderTextAlign.justify,
    this.fontFamily = ReaderFontFamily.system,
  });

  /// 字号的合法区间。
  static const double minZoom = 0.6;
  static const double maxZoom = 2.0;

  /// 页边距的合法区间（逻辑像素）。
  static const double minMargin = 0.0;
  static const double maxMargin = 96.0;

  /// 排版细节的合法区间。
  static const double minLineHeight = 1.2;
  static const double maxLineHeight = 2.4;
  static const double minParagraphSpacing = 0.0;
  static const double maxParagraphSpacing = 2.0;
  static const double minTextIndent = 0.0;
  static const double maxTextIndent = 4.0;

  ReaderSettings copyWith({
    double? zoom,
    double? marginTop,
    double? marginBottom,
    double? marginLeft,
    double? marginRight,
    int? themeIndex,
    ReaderLinkHandling? linkHandling,
    bool? handleIntraLink,
    ReaderPageAnimation? pageAnimation,
    bool? volumeKeyTurnsPage,
    double? lineHeight,
    double? paragraphSpacing,
    double? textIndent,
    ReaderTextAlign? textAlign,
    ReaderFontFamily? fontFamily,
  }) {
    return ReaderSettings(
      zoom: zoom ?? this.zoom,
      marginTop: marginTop ?? this.marginTop,
      marginBottom: marginBottom ?? this.marginBottom,
      marginLeft: marginLeft ?? this.marginLeft,
      marginRight: marginRight ?? this.marginRight,
      themeIndex: themeIndex ?? this.themeIndex,
      linkHandling: linkHandling ?? this.linkHandling,
      handleIntraLink: handleIntraLink ?? this.handleIntraLink,
      pageAnimation: pageAnimation ?? this.pageAnimation,
      volumeKeyTurnsPage: volumeKeyTurnsPage ?? this.volumeKeyTurnsPage,
      lineHeight: lineHeight ?? this.lineHeight,
      paragraphSpacing: paragraphSpacing ?? this.paragraphSpacing,
      textIndent: textIndent ?? this.textIndent,
      textAlign: textAlign ?? this.textAlign,
      fontFamily: fontFamily ?? this.fontFamily,
    );
  }

  /// 当前生效的主题预设（自带越界兜底）。
  ReaderThemePreset get preset => ReaderThemePreset.fromIndex(themeIndex);

  /// 两个设置是否只差「颜色」。
  bool sameLayoutAs(ReaderSettings other) =>
      zoom == other.zoom &&
      marginTop == other.marginTop &&
      marginBottom == other.marginBottom &&
      marginLeft == other.marginLeft &&
      marginRight == other.marginRight &&
      // 排版细节同样会改变「一页装多少字」——必须算进布局维度，否则改行距后不会按比例恢复位置，读者会被弹回章首附近。
      lineHeight == other.lineHeight &&
      paragraphSpacing == other.paragraphSpacing &&
      textIndent == other.textIndent &&
      textAlign == other.textAlign &&
      fontFamily == other.fontFamily;

  @override
  bool operator ==(Object other) =>
      other is ReaderSettings &&
      other.zoom == zoom &&
      other.marginTop == marginTop &&
      other.marginBottom == marginBottom &&
      other.marginLeft == marginLeft &&
      other.marginRight == marginRight &&
      other.themeIndex == themeIndex &&
      other.linkHandling == linkHandling &&
      other.handleIntraLink == handleIntraLink &&
      other.pageAnimation == pageAnimation &&
      other.volumeKeyTurnsPage == volumeKeyTurnsPage &&
      other.lineHeight == lineHeight &&
      other.paragraphSpacing == paragraphSpacing &&
      other.textIndent == textIndent &&
      other.textAlign == textAlign &&
      other.fontFamily == fontFamily;

  @override
  int get hashCode => Object.hash(
    zoom,
    marginTop,
    marginBottom,
    marginLeft,
    marginRight,
    themeIndex,
    linkHandling,
    handleIntraLink,
    pageAnimation,
    volumeKeyTurnsPage,
    lineHeight,
    paragraphSpacing,
    textIndent,
    textAlign,
    fontFamily,
  );

  @override
  String toString() =>
      'ReaderSettings(zoom=${zoom.toStringAsFixed(2)}, '
      'margins=($marginTop,$marginBottom,$marginLeft,$marginRight), '
      'theme=${preset.label}, link=${linkHandling.name}, '
      'animation=${pageAnimation.name}, volumeKey=$volumeKeyTurnsPage, '
      'lineHeight=$lineHeight, para=$paragraphSpacing, indent=$textIndent, '
      'align=${textAlign.name}, font=${fontFamily.name})';
}

/// 翻页动画风格。
enum ReaderPageAnimation {
  /// 不做动画：翻页瞬间完成
  none,

  /// 平移滑动：安卓截图滑页（截当前页 → 滑走 → 露出已就位的新页）
  slide;

  static ReaderPageAnimation fromIndex(int? index) {
    if (index == null) return slide;
    final values = ReaderPageAnimation.values;
    if (index < 0 || index >= values.length) return slide;
    return values[index];
  }

  String get label {
    switch (this) {
      case ReaderPageAnimation.none:
        return '无';
      case ReaderPageAnimation.slide:
        return '滑动';
    }
  }

  /// 要不要真的播动画。
  bool get enabled => this != ReaderPageAnimation.none;
}

/// 正文对齐方式。
enum ReaderTextAlign {
  /// 两端对齐：中文正文更像纸质书；
  justify('两端对齐', 'justify'),

  /// 左对齐：英文/代码多的书更好读，不会把单词间距拉得很开
  left('左对齐', 'left');

  const ReaderTextAlign(this.label, this.cssValue);

  final String label;

  /// 直接写进 CSS 的 `text-align`
  final String cssValue;

  static ReaderTextAlign fromIndex(int? index) {
    if (index == null) return justify;
    final values = ReaderTextAlign.values;
    if (index < 0 || index >= values.length) return justify;
    return values[index];
  }
}

/// 正文字体。
enum ReaderFontFamily {
  /// 系统默认（CSS 里的那套中文字体栈）
  system('系统', ''),

  /// 宋体（衬线）：长文阅读更像纸书
  serif(
    '宋体',
    '"Songti SC", "STSong", "Noto Serif CJK SC", '
        '"Source Han Serif SC", "SimSun", serif',
  ),

  /// 楷体：适合散文/古文
  kai('楷体', '"Kaiti SC", "STKaiti", "KaiTi", "Noto Serif CJK SC", serif');

  const ReaderFontFamily(this.label, this.cssStack);

  final String label;

  /// 下发给 JS 的 `font-family` 值；
  final String cssStack;

  static ReaderFontFamily fromIndex(int? index) {
    if (index == null) return system;
    final values = ReaderFontFamily.values;
    if (index < 0 || index >= values.length) return system;
    return values[index];
  }
}

/// 外链（http / https）的处理方式。
enum ReaderLinkHandling {
  /// 弹窗询问（默认）
  ask,

  /// 总是用系统浏览器打开
  always,

  /// 从不打开：点击退化成普通点击（翻页）
  never;

  static ReaderLinkHandling fromIndex(int? index) {
    if (index == null) return ask;
    final values = ReaderLinkHandling.values;
    if (index < 0 || index >= values.length) return ask;
    return values[index];
  }

  /// 设置页显示的名字。
  String get label {
    switch (this) {
      case ReaderLinkHandling.ask:
        return '每次询问';
      case ReaderLinkHandling.always:
        return '总是打开';
      case ReaderLinkHandling.never:
        return '从不打开';
    }
  }
}

/// 阅读器的主题预设。
enum ReaderThemePreset {
  /// 标准（项目纸色，接近纸质书）
  standard(surfaceHex: '#FBF8F3', onSurfaceHex: '#2B2B2B', label: '标准'),

  /// 米黄护眼
  sepia(surfaceHex: '#F5EFE0', onSurfaceHex: '#3B3226', label: '米黄'),

  /// 豆沙绿（低饱和绿底，长时间阅读不刺眼）
  matcha(surfaceHex: '#E3EDE0', onSurfaceHex: '#2B3A2A', label: '豆沙绿'),

  /// 夜间 不是「纯黑 + 纯白」：那样对比度过高，长时间读会累。
  night(surfaceHex: '#1A1A1A', onSurfaceHex: '#C9C9C9', label: '夜间');

  const ReaderThemePreset({
    required this.surfaceHex,
    required this.onSurfaceHex,
    required this.label,
  });

  /// 纸色（CSS 用）。
  final String surfaceHex;

  /// 正文色（CSS 用）。
  final String onSurfaceHex;

  /// 设置页上显示的名字。
  final String label;

  /// 正文与纸色的 WCAG 对比度（1.0–21.0）。
  double get contrastRatio => contrastRatioForHex(surfaceHex, onSurfaceHex);

  /// 是否达到 WCAG AA 正文标准。
  bool get passesAa => contrastRatio >= kWcagAa;

  /// 安全地把持久化的 int 还原成枚举：越界一律回落到 [standard]。
  static ReaderThemePreset fromIndex(int? index) {
    if (index == null) return standard;
    final values = ReaderThemePreset.values;
    if (index < 0 || index >= values.length) return standard;
    return values[index];
  }

  /// 设置页用：按声明顺序列出全部预设。
  static List<ReaderThemePreset> get all => values;
}
