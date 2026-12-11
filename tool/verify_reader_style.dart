// 阅读样式（CSS 常量）的验证，不依赖 flutter_tester。
//
//   dart run tool/verify_reader_style.dart
//
// 为什么不用 `flutter test test/reader_style_test.dart`：
// 本机 flutter_tester 起不来（WebSocketException: Invalid WebSocket upgrade request）。
// 而 reader_style.dart 依赖 flutter/material 与 flutter_inappwebview，`dart run` 也 import 不了，
// 所以这里按「读源码文本 + 提取 r'''…''' 常量」的方式验证 —— 与 page_turn_contract_test 同思路，
// 验证的仍是真实常量内容（不是复制一份副本）。
//
// 守的是 12-05 那次 P0 的三条教训：
// 1. 分页关键声明必须带 fallback（变量缺失时整条声明会被丢弃）；
// 2. touch-action 必须落在 body（滚动容器）上，且配 overscroll-behavior；
// 3. 宽度约束必须是白名单，不能再出现通配 `body * { max-width: <列宽> }`。

import 'dart:io';

int _passed = 0;

void check(bool condition, String name) {
  if (!condition) {
    throw StateError('FAIL: $name');
  }
  _passed++;
}

const _sourcePath =
    'lib/src/features/reader/presentation/reader_style.dart';

/// 从源码里抽出一个 `const String <name> = r'''…''';` 常量的正文。
String extractRawString(String source, String name) {
  final marker = "const String $name = r'''";
  final start = source.indexOf(marker);
  if (start < 0) {
    throw StateError('FAIL: 找不到常量 $name（源码结构变了？）');
  }
  final from = start + marker.length;
  final end = source.indexOf("'''", from);
  if (end < 0) {
    throw StateError('FAIL: 常量 $name 的 r\'\'\' 未闭合');
  }
  return source.substring(from, end);
}

void main() {
  final file = File(_sourcePath);
  if (!file.existsSync()) {
    throw StateError('FAIL: 找不到 $_sourcePath（请在项目根目录执行）');
  }
  final source = file.readAsStringSync();

  final css = extractRawString(source, 'kReaderPaginationCss');
  _passed++; // 提取成功即视为一项

  // ① 分页四行齐全，且关键声明带 fallback
  check(
    css.contains('column-width: var(--reader-safe-width, 100vw)'),
    'column-width 带 fallback',
  );
  check(
    css.contains('height: var(--reader-safe-height, 100vh)'),
    'body height 带 fallback',
  );
  check(
    css.contains('padding-right: calc(\n    100vw - var(--reader-safe-width, 100vw)'),
    'html padding-right 带 fallback',
  );
  check(
    css.contains('column-gap: var(--reader-column-gap, 0px)'),
    'column-gap 走变量且默认 0',
  );
  check(css.contains('column-fill: auto'), 'column-fill: auto');

  // ② touch-action 必须在 body 块内，且配 overscroll-behavior（P0 真根因）
  final bodyBlock = RegExp(r'\nbody \{([\s\S]*?)\n\}').firstMatch(css)?.group(1);
  check(bodyBlock != null, '存在 body 规则块');
  check(bodyBlock!.contains('touch-action: none'), 'body 块内有 touch-action');
  check(
    bodyBlock.contains('overscroll-behavior: contain'),
    'body 块内有 overscroll-behavior',
  );

  // html 上那条是给旧内核的冗余，不足以覆盖 body —— 但也不能被删掉
  final htmlBlock = RegExp(r'\nhtml \{([\s\S]*?)\n\}').firstMatch(css)?.group(1);
  check(
    htmlBlock != null && htmlBlock.contains('touch-action: none'),
    'html 块内也有 touch-action',
  );

  // ③ 宽度约束是白名单，不再通配压宽
  check(
    css.contains('p, li, dd, dt, blockquote'),
    '白名单：段落级元素',
  );
  check(
    css.contains('div, section, article, figure, table, pre'),
    '白名单：块级容器',
  );
  check(css.contains('max-width: 100% !important'), '段落 max-width: 100%');
  check(
    !css.contains('max-width: var(--reader-safe-width)'),
    '已删除「通配压到列宽」的写法',
  );
  // `body *` 块本身保留（orphans / widows / word-break），但不得再含 max-width
  final starBlock = RegExp(r'\nbody \* \{([\s\S]*?)\n\}').firstMatch(css)?.group(1);
  check(starBlock != null, '存在 body * 规则块');
  check(!starBlock!.contains('max-width'), 'body * 块内不再压 max-width');

  // ④ 图片高度：55% 页高（制作信息页图文同页）
  check(
    css.contains('max-height: calc(var(--reader-safe-height, 100vh) * 0.55)'),
    '图片 max-height 55% 且带 fallback',
  );

  // ignore: avoid_print
  print('verify_reader_style: $_passed 项通过');
}
