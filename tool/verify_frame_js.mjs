// kFrameControllerJs 的静态校验（不需要浏览器、不需要 flutter test）。
//
//   node tool/verify_frame_js.mjs
//
// 校验内容与 verify_probe_js.mjs 同思路：切 r''' 常量 → 语法编译 → 结构断言。
// 真机行为（iframe 渲染、分页几何）这里证明不了，只能上设备。

import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const srcPath = path.join(root, 'lib/src/web/frame_script.dart');
const dartSource = fs.readFileSync(srcPath, 'utf8');

const marker = 'const String kFrameControllerJs = r\'\'\'';
const start = dartSource.indexOf(marker);
if (start < 0) {
  throw new Error('无法定位 kFrameControllerJs 常量');
}
const end = dartSource.indexOf("''';", start + marker.length);
if (end < 0) throw new Error('kFrameControllerJs 未闭合');
const js = dartSource.slice(start + marker.length, end);

let passed = 0;
function check(cond, name) {
  if (!cond) throw new Error(`FAIL: ${name}`);
  passed++;
}

// ① 注入安全
check(!js.includes('</script>'), '不含 </script>');
check(!js.includes("'''"), "不含 '''");

// ② 语法
try {
  new vm.Script(js, { filename: 'kFrameControllerJs.js' });
  passed++;
} catch (e) {
  throw new Error(`FAIL: 语法编译不通过 → ${e.message}`);
}

// ③ minSdk 24 老内核：禁 ES6+
check(!/=>/.test(js), '不含箭头函数');
check(!/`/.test(js), '不含模板字符串');
check(!/\b(let|const)\s/.test(js), '只用 var');
check(!/\bclass\s/.test(js), '不含 class');

// ④ 结构：frameApi 方法表
const methods = [
  'init',
  'loadFrame',
  'goToPage',
  'updateTheme',
  'setAnchors',
  'restoreScrollRatio',
  'scrollToAnchor',
  'checkTapElementAt',
  'debugGeometry',
];
for (const m of methods) {
  check(new RegExp(`\\b${m}\\s*:`).test(js), `frameApi 含 ${m}`);
}

// ⑤ 关键部件
const parts = [
  ['window.frameApi', '挂载点'],
  ['window.FlutterBridge', '上行桥'],
  ['onEventFinished', 'token 回执'],
  ['onPageCountReady', '页数上报'],
  ['onPageChanged', '当前页上报'],
  ['createElementNS', 'XML 命名空间兜底'],
  ['textContent', 'XML 正文'],
  ['contentDocument', '子文档访问'],
  ['scrollLeft', '程序化翻页'],
];
for (const [needle, label] of parts) {
  check(js.includes(needle), `${label}（${needle}）`);
}

// ⑥ 反例
check(!js.includes('srcdoc'), '不用 srcdoc');
check(!/\.innerHTML/.test(js), '不读 innerHTML（XML 下不可靠）');
check(!/allow-scripts/.test(js), '不把 allow-scripts 写回来');
check(!/addEventListener\('touch/.test(js), '不接 touch（手势交 Flutter）');

// ⑦ 语义：分页公式与 Dart 侧一致（scrollLeft / safeWidth 取整）
check(
  js.includes('? ((root && root.scrollHeight) || body.scrollHeight)'),
  'pageCount 降级时取滚动容器 scrollHeight',
);
check(js.includes('Math.round(size / s)'), 'pageCount 用 round(size/step)');
check(
  js.includes('((root && root.scrollTop) || 0)'),
  'pageIndex 降级时取滚动容器 scrollTop',
);

// ⑧ 骨架页 sandbox（跨文件断言，同 verify_probe_js）
const skeletonPath = path.join(root, 'lib/src/web/reader_skeleton.dart');
const skeleton = fs.readFileSync(skeletonPath, 'utf8');
const sandboxMatch = skeleton.match(/<iframe[^>]*sandbox="([^"]*)"/);
check(sandboxMatch != null, '骨架存在带 sandbox 的 iframe');
check(
  sandboxMatch[1] === 'allow-same-origin',
  `iframe sandbox 恰为 allow-same-origin（实际：${sandboxMatch[1]}）`,
);
check(skeleton.includes('pointer-events:none'), 'iframe 有 pointer-events:none');
check(skeleton.includes('$kFrameControllerJs'), '骨架内联 kFrameControllerJs');

// ⑨ Stage 2B：命中判定与摘要（真执行，不是字符串断言）
//
// 用一个最小 DOM 桩把脚本跑起来，直接调用 frameApi 的两个方法。
// 这能覆盖"分类是否正确"，覆盖不到真实排版/坐标（那只能上设备）。
function makeEl(tag, attrs = {}, rect = [0, 0, 10, 10]) {
  const el = {
    nodeType: 1,
    tagName: String(tag).toUpperCase(),
    className: attrs.class || '',
    id: attrs.id || '',
    href: attrs.abs || '',
    textContent: attrs.text || '',
    parentElement: null,
    getAttribute: (n) => (n in attrs ? attrs[n] : null),
    getBoundingClientRect: () => ({
      left: rect[0],
      top: rect[1],
      width: rect[2],
      height: rect[3],
    }),
    querySelectorAll: () => [],
  };
  return el;
}

function makeDoc({ hit = null, byId = {}, notes = [] } = {}) {
  return {
    elementFromPoint: () => hit,
    querySelectorAll: () => notes,
    getElementById: (id) => byId[id] || null,
    documentElement: null,
    body: null,
  };
}

function runWith(childDoc, parentExtra = {}) {
  const frameEl = { contentDocument: childDoc, contentWindow: null, src: '' };
  const documentStub = {
    getElementById: (id) => {
      if (id === 'frame-curr') return frameEl;
      if (id === 'reader-frame-base') return { content: { textContent: 'css' } };
      return null;
    },
    createElementNS: () => ({ setAttribute() {}, appendChild() {}, textContent: '' }),
    createElement: () => ({ setAttribute() {}, appendChild() {}, textContent: '' }),
    getElementsByTagName: () => [],
    fonts: null,
    body: null,
    documentElement: null,
    baseURI: 'epub://localhost/book/h/OEBPS/Text/C.xhtml',
    ...parentExtra,
  };
  const ctx = {
    window: {},
    document: documentStub,
    setTimeout: () => 0,
    clearTimeout: () => {},
    requestAnimationFrame: () => 0,
    Promise,
    JSON,
    Math,
    String,
    Number,
    Object,
    isFinite,
    decodeURIComponent,
    console,
  };
  ctx.window = ctx;
  vm.createContext(ctx);
  new vm.Script(js, { filename: 'kFrameControllerJs.js' }).runInContext(ctx);
  return ctx.window.frameApi;
}

// classifyHref：内链 / 同章锚点 / 外链 / 空
{
  const api = runWith(makeDoc());
  check(api.classifyHref('') === 'none', '空 href → none');
  check(api.classifyHref('#note1') === 'anchor', '#id → anchor');
  check(api.classifyHref('../Text/Chapter_2.xhtml') === 'internal', '相对路径 → internal');
  check(api.classifyHref('https://example.com/a') === 'external', 'https → external');
  check(api.classifyHref('mailto:a@b.c') === 'external', 'mailto → external');
}

// checkTapElementAt：链接 / 锚点 / 图片 / 空白
{
  const a = makeEl('a', { href: '../Text/C2.xhtml', abs: 'epub://localhost/book/h/OEBPS/Text/C2.xhtml' });
  let api = runWith(makeDoc({ hit: a }));
  let hit = JSON.parse(api.checkTapElementAt(50, 50));
  check(hit.kind === 'link', '点内链 → link');
  check(hit.href.startsWith('epub://'), 'link 返回绝对 epub:// 地址');

  const anchor = makeEl('a', { href: '#sec2' });
  api = runWith(makeDoc({ hit: anchor }));
  hit = JSON.parse(api.checkTapElementAt(50, 50));
  check(hit.kind === 'anchor', '点 #id → anchor');
  check(hit.rawHref === '#sec2', 'anchor 保留原始 href');

  const img = makeEl('img', { src: 'x.jpg' });
  api = runWith(makeDoc({ hit: img }));
  hit = JSON.parse(api.checkTapElementAt(50, 50));
  check(hit.kind === 'image', '点图片 → image');

  api = runWith(makeDoc({ hit: makeEl('p') }));
  hit = JSON.parse(api.checkTapElementAt(50, 50));
  check(hit.kind === 'none', '点正文 → none');
}

// 脚注：20px 容错 + noteref 按 id 取内容
{
  const target = makeEl('aside', { id: 'n1' }, [0, 0, 5, 5]);
  target.textContent = '  这是   脚注正文  ';
  const note = makeEl('a', { role: 'doc-noteref', href: '#n1' }, [0, 0, 8, 8]);
  const api = runWith(makeDoc({ hit: makeEl('p'), notes: [note], byId: { n1: target } }));
  const hit = JSON.parse(api.checkTapElementAt(4, 4));
  check(hit.kind === 'footnote', '邻近 20px 内命中脚注');
  check(String(hit.html).length > 0, '脚注返回非空内容');

  // 超过 20px 不应命中
  const far = runWith(makeDoc({ hit: makeEl('p'), notes: [note], byId: { n1: target } }));
  const farHit = JSON.parse(far.checkTapElementAt(200, 200));
  check(farHit.kind === 'none', '超出容错半径不误判脚注');
}

// excerptAtAnchor：压缩空白 / 截断 / 兄弟节点兜底
{
  const empty = makeEl('h2', { id: 'a' });
  const sibling = makeEl('p', { id: 'b' });
  sibling.textContent = '  兄弟节点   文本  ';
  empty.nextElementSibling = sibling;
  let api = runWith(makeDoc({ byId: { a: empty } }));
  check(api.excerptAtAnchor('a', 120) === '兄弟节点 文本', '空节点退到兄弟节点并压缩空白');

  const long = makeEl('p', { id: 'c' });
  long.textContent = 'x'.repeat(300);
  api = runWith(makeDoc({ byId: { c: long } }));
  const excerpt = api.excerptAtAnchor('c', 120);
  check(excerpt.length === 121 && excerpt.endsWith('…'), '超长摘要按 120 字截断加省略号');

  api = runWith(makeDoc({ byId: {} }));
  check(api.excerptAtAnchor('missing', 120) === '', '锚点不存在返回空串');
}

// ⑩ Stage 4A：资源就绪门 / 样式自愈 / 三帧一致
check(/GATE_TIMEOUT_MS\s*=\s*1200/.test(js), '资源门封顶 1200ms');
check(js.includes('function resourceGate('), '存在 resourceGate');
check(js.includes("addEventListener('error'"), '图片 error 也计入就绪');
check(
  js.includes("return resourceGate('curr')") ||
    js.includes('return resourceGate("curr")'),
  'loadFrame 走资源门',
);
check(js.includes('head.appendChild(el)'), '样式自愈：把 style 移到 head 末尾');
check(js.includes('slotPagesByUrl'), '记录每帧装载页数');
check(js.includes('三帧页数不一致'), '轮播后校验页数一致性');

// ⑪ Stage 4B：降级态与有界重排的接口面
check(js.includes('function applyDegraded('), '存在 applyDegraded');
check(js.includes("['column-width', 'auto']"), '降级切单列（column-width auto）');
check(js.includes("['overflow-y', 'auto']"), '降级允许纵向滚动');
check(js.includes('function scrollRoot('), '滚动容器取 scrollingElement');
check(
  js.includes("applyProps(d.documentElement, ROOT_DEGRADE_PROPS"),
  '降级样式同时作用于 html（body 不是滚动容器）',
);
check(js.includes('setDegraded: function'), '暴露 setDegraded');
check(js.includes('scrollBy: function'), '暴露 scrollBy');
check(
  js.includes('if (root) root.scrollTop = target * step();'),
  'goToPage 在降级态滚 scrollingElement',
);

// ⑫ 脚注候选集：XHTML 的 epub:type 是命名空间属性，CSS 选择器匹配不到
check(!js.includes('[epub\\:type]'), '不依赖 CSS 匹配命名空间属性 epub:type');
check(js.includes("'a, img, span.notes"), '脚注候选集按标签取，避免命名空间选择器失效');

// ⑬ 普通图片的 alt 不能当脚注（否则图片页会吞掉翻页点击）
check(
  js.includes("var zy = dAttr(img, 'zy-footnote');"),
  '图片脚注只认 zy-footnote，不认 alt',
);
check(
  !js.includes("dAttr(img, 'zy-footnote') || dAttr(img, 'alt')"),
  '已移除 alt 兜底',
);

console.log(`verify_frame_js: ${passed} 项通过`);
