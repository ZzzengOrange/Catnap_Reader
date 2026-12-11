import 'frame_script.dart';

/// 阅读器骨架页：固定宿主文档，唯一执行 JS 的地方。
///
/// 架构（Stage 2.0 微探针已实测通过，见迁移手册「附录 Z++」）：
/// - 父页（本骨架）跑 `kFrameControllerJs`，负责注入 CSS、读几何、写 `scrollLeft`；
/// - `<iframe>` 是**纯文档**，`sandbox="allow-same-origin"`（无 `allow-scripts`，章节脚本不执行）；
/// - 手势由 Flutter 层接管（iframe `pointer-events:none`），真手指触摸不会进 iframe。
///
/// 关键约束（都有实测依据，别改回去）：
/// - `sandbox` 必须是**精确**的 `allow-same-origin`：多带 `allow-scripts` 等价于无 sandbox；
/// - `scrolling="no"` 只锁用户滚动/滚动条，**不锁** `body.scrollLeft` 的程序化写入；
/// - `transparentBackground: true` 下，`html/body` 与 iframe 三处都要写纸色，否则露黑；
/// - iframe 不写 `src`，章节 URL 由 `loadFrame` 运行时注入（每次 `src` 都是新文档，需重新注入）。
/// - 正文字体 CSS 通过 `<template id="reader-frame-base">` 常驻父页：template
///   内容惰性（不会作用到骨架自身），`textContent` 可取原文，`pump` 把它注入子文档。
///   这样 CSS 不再经 `evaluateJavascript` 传参（Stage 2 方案 A）。
String buildReaderSkeletonHtml({
  required String paperHex,
  required String baseCss,
}) {
  assert(
    !baseCss.contains('</template'),
    'baseCss 不能包含 </template，否则会提前闭合宿主节点',
  );
  return '''
<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no">
<style>
html,body{margin:0;padding:0;width:100%;height:100%;overflow:hidden;background:$paperHex}
#frame-prev,#frame-curr,#frame-next,#frame-temp{position:absolute;inset:0;width:100%;height:100%;border:0;display:block;background:$paperHex;pointer-events:none;opacity:0;z-index:1}
#frame-curr{opacity:1;z-index:2}
</style>
</head>
<body>
<iframe id="frame-prev" sandbox="allow-same-origin" scrolling="no" title="previous"></iframe>
<iframe id="frame-curr" sandbox="allow-same-origin" scrolling="no" title="chapter"></iframe>
<iframe id="frame-next" sandbox="allow-same-origin" scrolling="no" title="next"></iframe>
<iframe id="frame-temp" sandbox="allow-same-origin" scrolling="no" title="temp"></iframe>
<template id="reader-frame-base">$baseCss</template>
<script>$kFrameControllerJs</script>
</body>
</html>
''';
}
