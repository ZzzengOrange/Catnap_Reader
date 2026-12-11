import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../../../web/reader_api.dart';

/// 阅读器样式与 WebView 初始设置（新旧两条渲染链路共用）。
///
/// CSS 分两层：
/// 1. [kReaderCss]：正文排版（字体/行高/段距/缩进/图片），单文档链路直接注入章节；
/// 2. [kReaderPaginationCss]：多列分页几何，**列宽由 body 的 width 决定**，
///    html 的 padding-right 只负责把内容区框出来，两者必须同时成立；
/// 3. [kReaderAllCss]：上面两段拼接，FrameRenderer 经 `frameApi.init` 下发给骨架页。
///
/// 分页几何契约（改动后必须跑 9 组几何自检，见交接文档 Stage 2 验收）：
/// - `body.width == --reader-safe-width` 且 `column-width` 同值；
/// - `html` 和 `body` 都要写 `touch-action: none`（该属性不继承）；
/// - 每个 `var()` 都要带 fallback，否则整条声明会被浏览器丢弃；
/// - 不再用 `calc(100vw - ...)` 反推列宽，也不再用 `body * { max-width }` 通配。
///
/// 主题色由 JS（旧链路 `updateTheme` / 新链路 `frameApi.updateTheme`）写 CSS 变量，
/// 不要在 CSS 里再硬编码一套颜色。
///
/// 纸张颜色。
const Color kReaderPaperColor = Color(0xFFFBF8F3);

/// 正文颜色，同理只在这里定义一份。
const Color kReaderInkColor = Color(0xFF2B2B2B);

/// 纸色 / 墨色的十六进制镜像。
const String kReaderPaperHex = '#FBF8F3';
const String kReaderInkHex = '#2B2B2B';

/// 夜间模式的纸色 / 墨色。
const String kReaderNightSurfaceHex = '#1A1A1A';
const String kReaderNightInkHex = '#C9C9C9';

/// 正文的基准字号（100% 时的大小，逻辑像素）。
const double kReaderBaseFontSize = 18;

/// 日间主题（下发给 JS 的形态）。
const ReaderThemePayload kReaderLightTheme = ReaderThemePayload(
  surfaceColor: kReaderPaperHex,
  textColor: kReaderInkHex,
  fontSize: kReaderBaseFontSize,
);

/// 夜间主题。
const ReaderThemePayload kReaderNightTheme = ReaderThemePayload(
  surfaceColor: kReaderNightSurfaceHex,
  textColor: kReaderNightInkHex,
  fontSize: kReaderBaseFontSize,
);

/// 把 `#RRGGBB` / `#AARRGGBB` 解析成 [Color]。
Color readerColorFromHex(String hex, {Color fallback = kReaderPaperColor}) {
  var value = hex.trim();
  if (value.startsWith('#')) value = value.substring(1);
  if (value.length == 6) value = 'FF$value';
  if (value.length != 8) return fallback;

  final parsed = int.tryParse(value, radix: 16);
  return parsed == null ? fallback : Color(parsed);
}

/// 注入的 `<style>` 标签 id，方便以后用 JS 动态改字号：`document.getElementById('reader-style')`
const String kReaderStyleTagId = 'reader-style';

const String kReaderCss = r'''

:root {
  --reader-surface: #FBF8F3;
  --reader-text: #2B2B2B;
  --reader-font-size: 18px;
  --reader-zoom: 1;
  
  --reader-line-height: 1.8;
  --reader-para-spacing: 0.9em;
  --reader-text-indent: 2em;
  --reader-text-align: justify;
  
  --reader-font-family:
    -apple-system, BlinkMacSystemFont,
    "PingFang SC", "HarmonyOS Sans SC", "MiSans",
    "Noto Sans CJK SC", "Source Han Sans SC",
    "Microsoft YaHei", sans-serif;
}

html {
  /* 关掉 WebView 的自动字号调整：否则横竖屏切换时字号会跳 */
  -webkit-text-size-adjust: 100%;
  text-size-adjust: 100%;
}

body {
  margin: 0;
  /* 页边距：上 右 下 左。底部留多一点，手指往上滑时不至于贴边 */
  padding: 24px 20px 56px;

  /* 背景色。WebView 设了 transparentBackground: true，
     所以这里的颜色才是最终看到的纸色。
     用变量而不是硬编码：换主题时 JS 只改变量，不用重写整段 CSS。 */
  background: var(--reader-surface);
  color: var(--reader-text);

  /* 中文字体栈：从左往右找第一个系统里存在的。
     iOS/macOS 命中 PingFang SC；
     Android 华为/小米命中 HarmonyOS Sans / MiSans；
     原生 Android 命中 Noto Sans CJK SC；
     Windows 调试时命中 Microsoft YaHei */
  
  font-family: var(--reader-font-family) !important;
  font-size: var(--reader-font-size);
  line-height: var(--reader-line-height) !important;
  text-align: var(--reader-text-align) !important;
  /* 长英文单词/URL 不要撑破屏幕 */
  word-break: break-word;
  overflow-wrap: break-word;
  /* 选中文字时不要出现 iOS 那种半透明蓝块 */
  -webkit-tap-highlight-color: transparent;
}

p {
  margin: 0 0 var(--reader-para-spacing) !important;
  text-indent: var(--reader-text-indent) !important;
}

/* 用户的行距/字体要压过书里自带的 p / div 规则。
   只放开"字体 + 行高"，不碰 text-align ——
   书里常用 text-align:center 做图片页/诗歌，强行对齐会毁掉版式。 */
body, p, div, li, blockquote, td {
  font-family: var(--reader-font-family) !important;
  line-height: var(--reader-line-height) !important;
}

/* 标题不要跟着缩进，且上下留白 */
h1, h2, h3, h4, h5, h6 {
  text-indent: 0 !important;
  line-height: 1.4;
  margin: 1.2em 0 0.6em;
  font-weight: 600;
}

/* 引用、诗歌等块级元素不缩进（包括它们内部的 p） */
blockquote, div.poem, .epub-type-container {
  text-indent: 0 !important;
}
blockquote p, div.poem p, .epub-type-container p {
  text-indent: 0 !important;
}

img, svg, video {
  max-width: 100%;
  height: auto;
}

/* 表格不要溢出 */
table { max-width: 100%; }

/* 章末多加一点留白，滚动到底时不至于贴着工具栏 */
body > *:last-child { margin-bottom: 24px; }
''';

/// 多列分页样式：只设置 body 的列宽/列距/列高，页数由浏览器计算。
const String kReaderPaginationCss = r'''
/* ── 第 1 层：html 负责"把内容区框出来" ────────────────────────── */
html {
  box-sizing: border-box !important;
  margin: 0 !important;
  padding: 0 !important;

  /* 上 / 左内边距 = 阅读区与屏幕边缘的留白 */
  padding-top: var(--reader-pad-top, 0px) !important;
  padding-left: var(--reader-pad-left, 0px) !important;
  
  /* 每个 var() 都带 fallback：CSS 里若引用了未定义且无默认值的变量，
     整条声明会被丢弃（不是回退到上一条），留白就会算成 0。 */
  padding-right: calc(
    100vw - var(--reader-safe-width, 100vw) - var(--reader-pad-left, 0px)
  ) !important;
  padding-bottom: calc(
    100vh - var(--reader-safe-height, 100vh) - var(--reader-pad-top, 0px)
  ) !important;

  width: 100vw !important;
  height: 100vh !important;
  overflow: hidden !important;
  background: transparent !important;

  /* 关掉浏览器自己的手势处理：点击/滑动全部由控制器 JS 接管 */
  touch-action: none !important;
  -webkit-user-select: none !important;
  user-select: none !important;
  -webkit-touch-callout: none !important;
  -webkit-tap-highlight-color: transparent !important;

  text-align: var(--reader-text-align) !important;
  
  font-size: calc(16px * var(--reader-zoom, 1)) !important;
  -webkit-text-size-adjust: none !important;
  text-size-adjust: none !important;
}

/* ── 第 2 层：body 就是那个"多列容器" ─────────────────────────── */
body {
  box-sizing: border-box !important;
  margin: 0 !important;
  padding: 0 !important;
  /* 容器宽直接钉成 safeWidth，而不是 100%。
     用 100% 时，实际宽度依赖 html 上
     `padding-right: calc(100vw - safeWidth - padLeft)` 精确成立；
     一旦该表达式失效（变量缺失、calc 结果为负等），内容区就会变宽，
     `column-width` 便能再塞进一列 —— 表现为「一屏两列、右侧文字被裁」。
     钉死成列宽本身即可保证「一屏一列」。 */
  width: var(--reader-safe-width, 100%) !important;
  height: var(--reader-safe-height, 100vh) !important;
  background: transparent !important;

  
  font-size: calc(var(--reader-font-size, 18px) * var(--reader-zoom, 1))
    !important;

  
  column-width: var(--reader-safe-width, 100vw) !important;
  column-gap: var(--reader-column-gap, 0px) !important;
  column-fill: auto !important;   /* 从左到右填满，不要"均衡分配" */
  /* 横向翻页：横向可滚、纵向锁死 */
  overflow-x: auto !important;
  overflow-y: hidden !important;

  /* 触摸手势必须全部交给控制器 JS（document 上的 click/swipe 监听）。
     注意 touch-action 不继承：写在 html 上不影响 body，而 body 才是
     真正的滚动容器。漏了这一条时，横向拖动会让浏览器原生滚动 body，
     手指松开后停在半页位置（例如 1031px，而不是 320 的整数倍），
     屏幕上就同时出现两列的边缘 —— 表现为「一屏两列 + 文字错位」。
     overscroll-behavior 再挡掉边界回弹，避免松手后又滑回一点。 */
  touch-action: none !important;
  overscroll-behavior: contain !important;

  /* 滚动条必须藏掉，否则会占掉几像素，让列宽出现小数 */
  scrollbar-width: none;
}
body::-webkit-scrollbar,
body::-webkit-scrollbar:horizontal,
body::-webkit-scrollbar:vertical {
  -webkit-appearance: none !important;
  display: none !important;
  width: 0 !important;
  height: 0 !important;
}

/* ── 第 3 层：内容规则 ───────────────────────────────────────── */
body * {
  /* 孤行 / 寡行：一段的最后 1 行不要单独留在列尾 */
  orphans: 1;
  widows: 1;
  word-break: break-word !important;
  overflow-wrap: break-word !important;
}

/* 宽度约束只给真正的"文字块"。
   以前用通配规则 `body * { max-width: <列宽> }`，会把 div / section / figure
   一律压到一列宽 —— 书里常把整章套在一个 div 里，压缩后文字会挤成团、
   与分列打架。改成白名单并用百分比，宽度天然跟着父级列宽走。
   `!important` 只留给会被书内样式反向覆盖的段落级元素。 */
p, li, dd, dt, blockquote {
  max-width: 100% !important;
}

div, section, article, figure, table, pre {
  max-width: 100%;
}

img, svg, video {
  object-fit: contain;
  height: auto !important;
  /* 比一列还高的图片只能缩小，否则会溢出破坏分页。
     但不能放到「整页高」：图 + 紧随其后的文字会被拆到不同列，
     制作信息页 / 插图页就会读成「只有图、没有字」。
     留出约 45% 的高度给文字，让图文尽量同页。 */
  max-height: calc(var(--reader-safe-height, 100vh) * 0.55) !important;
  
  break-inside: avoid;
  page-break-inside: avoid;
  -webkit-column-break-inside: avoid;
}

figure, pre, blockquote {
  margin: 0;
  padding: 0;
  break-inside: avoid;
  page-break-inside: avoid;
  -webkit-column-break-inside: avoid;
}

/* 标题后面不要留一个孤零零的标题在列尾 */
h1, h2, h3, h4, h5, h6 {
  break-after: avoid;
  page-break-after: avoid;
}

a {
  cursor: default !important;
}
''';

const String kReaderAllCss = '$kReaderCss\n$kReaderPaginationCss';

/// 把阅读样式（以及额外脚本）注入到一份 XHTML 里。
String injectReaderStyle(
  String xhtml, {
  String css = kReaderCss,
  bool rightToLeft = false,
  String extraHead = '',
}) {
  // RTL（竖排/日漫）时把段落方向也翻过来
  final rtlCss = rightToLeft ? 'body { direction: rtl; }\n' : '';

  // 大小写都可能，统一转小写找位置（位置索引对 ASCII 是等长的）
  final lower = xhtml.toLowerCase();

  final hasViewport =
      lower.contains('name="viewport"') || lower.contains("name='viewport'");
  final viewportTag = hasViewport
      ? ''
      : '<meta name="viewport" content="width=device-width, initial-scale=1.0, '
            'maximum-scale=1.0, user-scalable=no" />';

  final head =
      '$viewportTag'
      '<style id="$kReaderStyleTagId">$rtlCss$css</style>'
      '$extraHead';

  final headEnd = lower.indexOf('</head>');
  if (headEnd != -1) {
    return xhtml.replaceRange(headEnd, headEnd, head);
  }

  final bodyStart = lower.indexOf('<body');
  if (bodyStart != -1) {
    // 这里补一个完整的 head，避免部分内核把 <style> 当成 body 内容
    return xhtml.replaceRange(
      bodyStart,
      bodyStart,
      '<head><meta charset="utf-8" />$head</head>',
    );
  }

  // 连 <body> 都没有：纯片段，当 HTML 塞进一个最小外壳
  return '''<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8" />
  $head
</head>
<body>$xhtml</body>
</html>''';
}

final InAppWebViewSettings kReaderWebViewSettings = InAppWebViewSettings(
  javaScriptEnabled: true,

  // 背景透明，纸色交给 CSS 的 body background
  transparentBackground: true,

  // 禁掉长按弹出的「复制/搜索/翻译」菜单，阅读器里很干扰
  disableContextMenu: true,
  disableLongPressContextMenuOnLinks: true,

  // 中文选中要按「字」而不是按「词」：中文没有空格分词，默认的 DYNAMIC 在 iOS 上长按选词很难用
  selectionGranularity: SelectionGranularity.CHARACTER,

  // 双指缩放关掉：字号由我们自己的设置面板控制
  supportZoom: false,

  // 允许页面读 file:// 与跨域资源
  allowFileAccessFromFileURLs: true,
  allowUniversalAccessFromFileURLs: true,

  // 拦截导航，先打开，防止点链接把阅读器顶掉
  useShouldOverrideUrlLoading: true,

  useShouldInterceptRequest: true,

  resourceCustomSchemes: ['epub'],

  // Android 上 WebView 与 Flutter 的合成方式。
  useHybridComposition: false,

  verticalScrollBarEnabled: false,
  horizontalScrollBarEnabled: false,
  overScrollMode: OverScrollMode.NEVER,
);
