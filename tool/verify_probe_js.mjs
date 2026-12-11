// kProbeJs 的静态校验（不需要浏览器、不需要 flutter test）。
//
//   node tool/verify_probe_js.mjs
//
// 只做能在 Node 里可靠做到的三件事：
// 1. 从 source 里切出 r'''…''' 常量（与 verify_reader_js.mjs 同一手法）；
// 2. 语法能被 V8 编译通过（vm.Script 只编译不执行）；
// 3. 结构断言：六个 check 键、四段探针函数、没有会截断 <script> 的字符串、没有 ES6+ 语法。
//
// 真机行为（contentDocument 是否可读、样式是否生效）这里证明不了，只能上设备。

import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const srcPath = path.join(
  root,
  'lib/src/features/reader/presentation/debug/probe_script.dart',
);
const dartSource = fs.readFileSync(srcPath, 'utf8');

// 按常量名定位，不用 indexOf("r'''")——文件开头的注释里可能出现同样的引号序列，
// 会切到注释里去（踩过一次）。
const marker = "const String kProbeJs = r'''";
const start = dartSource.indexOf(marker);
if (start < 0) {
  throw new Error('无法从 probe_script.dart 定位 kProbeJs 常量');
}
const end = dartSource.indexOf("''';", start + marker.length);
if (end < 0) {
  throw new Error('kProbeJs 的原始字符串未闭合');
}
const js = dartSource.slice(start + marker.length, end);

let passed = 0;
function check(cond, name) {
  if (!cond) throw new Error(`FAIL: ${name}`);
  passed++;
}

// ① 注入安全
check(!js.includes('</script>'), '探针 JS 里不含 </script>（注入不会截断标签）');
check(!js.includes("'''"), "探针 JS 里不含 '''（不会提前结束 Dart 原始字符串）");

// ② 语法
try {
  new vm.Script(js, { filename: 'kProbeJs.js' });
  passed++;
} catch (e) {
  throw new Error(`FAIL: 语法编译不通过 → ${e.message}`);
}

// ③ 老内核兼容：minSdk 24 的 WebView 可能很旧，禁止 ES6+ 语法
check(!/=>/.test(js), '不含箭头函数');
check(!/`/.test(js), '不含模板字符串');
check(!/\b(let|const)\s/.test(js), '只用 var 声明');
check(!/\bclass\s/.test(js), '不含 class');

// ④ 结构：六项判据的键必须在
const keys = [
  'loaded',
  'styleInjected',
  'eventDelivery',
  'scrollWritable',
  'geometry',
  'reinject',
];
for (const k of keys) {
  check(new RegExp(`\\b${k}\\s*:`).test(js), `checks 含 ${k}`);
}

// ⑤ 结构：关键部件必须在
const parts = [
  ['window.__probe', '全局挂载点'],
  ['function loadFrame', '加载 + generation 守卫'],
  ['function injectStyle', '样式注入'],
  ['function eventProbe', '事件可达'],
  ['function scrollProbe', 'scrollLeft 可写'],
  ['function geometry', '几何等式'],
  ['P.run = function', 'Dart 入口'],
  ['P.snapshot = function', '轮询回退入口'],
  ['createElementNS', 'XML 命名空间兜底'],
  ['textContent', 'XML 正文长度'],
  ['createEvent', '合成事件'],
];
for (const [needle, label] of parts) {
  check(js.includes(needle), `${label}（${needle}）`);
}

// ⑥ 反例：不允许出现会被误用的 API
check(!js.includes('srcdoc'), '不使用 srcdoc（会丢失文档 URL）');
check(!/\.innerHTML/.test(js), '不读 innerHTML（XML 下不可靠）');
check(!/allow-scripts/.test(js), '不把 allow-scripts 写回来');

// ⑦ 语义常量：目标 sandbox 与超时
const screenPath = path.join(
  root,
  'lib/src/features/reader/presentation/debug/iframe_probe_screen.dart',
);
const screen = fs.readFileSync(screenPath, 'utf8');

// 只看 iframe 标签上的 sandbox 取值，不做全文否定搜索——注释里会出现这个词。
const sandboxMatch = screen.match(/<iframe[^>]*sandbox="([^"]*)"/);
check(sandboxMatch != null, '骨架里存在带 sandbox 的 iframe');
check(
  sandboxMatch[1] === 'allow-same-origin',
  `iframe sandbox 恰为 allow-same-origin（实际：${sandboxMatch[1]}）`,
);
check(js.includes('TIMEOUT_MS = 6000'), '加载超时写成常量 6000ms');

console.log(`verify_probe_js: ${passed} 项通过`);
