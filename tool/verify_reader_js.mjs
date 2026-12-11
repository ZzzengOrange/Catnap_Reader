#!/usr/bin/env node

import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');

// 提取 JS 常量
const dartSource = fs.readFileSync(
  path.join(root, 'lib/src/web/reader_script.dart'),
  'utf8',
);
const start = dartSource.indexOf("r'''");
const end = dartSource.indexOf("''';", start);
if (start < 0 || end < 0) {
  throw new Error('无法从 reader_script.dart 提取 kReaderControllerJs');
}
const controllerJs = dartSource.slice(start + 4, end);
if (controllerJs.includes('</script>')) {
  throw new Error('控制器里出现 </script>，注入时会截断 <script> 标签');
}
if (/\b(?:var|let)\s+currentPage\b/.test(controllerJs)) {
  throw new Error('JS 不应缓存 currentPage：页码必须是 scrollLeft 的纯函数');
}

// 断言工具
const failures = [];

function assert(condition, message) {
  if (!condition) throw new Error(message);
}

function equal(actual, expected, label) {
  const a = JSON.stringify(actual);
  const b = JSON.stringify(expected);
  if (a !== b) throw new Error(`${label}: 期望 ${b}，实际 ${a}`);
}

// 假 DOM
function rect(left, top, width, height) {
  return {
    left,
    top,
    width,
    height,
    right: left + width,
    bottom: top + height,
  };
}

class FakeElement {
  constructor(tag, options = {}) {
    this.nodeType = 1;
    this.tagName = String(tag).toUpperCase();
    this.id = options.id ?? '';
    this.name = options.name ?? '';
    this.className = options.className ?? '';
    this.attributes = options.attributes ?? {};
    this.parentElement = null;
    this.children = [];
    this.style = {
      setProperty(key, value) {
        this[key] = value;
      },
    };
    this.innerHTML = options.innerHTML ?? '';
    this.src = options.src ?? '';
    this.currentSrc = options.currentSrc ?? options.src ?? '';
    this.nextElementSibling = null;
    this._rect = options.rect ?? rect(0, 0, 0, 0);
    this.listeners = new Map();

    this.scrollLeft = 0;
    this.scrollTop = 0;
    this.scrollWidth = options.scrollWidth ?? 0;
    this.scrollHeight = options.scrollHeight ?? 0;
    this.clientWidth = options.clientWidth ?? 0;
    this.clientHeight = options.clientHeight ?? 0;
  }

  get classList() {
    const self = this;
    const names = () =>
      String(self.className || '')
        .split(/\s+/)
        .filter(Boolean);
    return {
      contains(name) {
        return names().includes(name);
      },
      add(name) {
        if (!names().includes(name)) {
          self.className = [...names(), name].join(' ');
        }
      },
    };
  }

  get childElementCount() {
    return this.children.length;
  }

  get textContent() {
    return String(this.innerHTML || '').replace(/<[^>]*>/g, '');
  }

  get outerHTML() {
    const tag = this.tagName.toLowerCase();
    const attrs = Object.entries(this.attributes)
      .map(([k, v]) => ` ${k}="${v}"`)
      .join('');
    const cls = this.className ? ` class="${this.className}"` : '';
    const id = this.id ? ` id="${this.id}"` : '';
    return `<${tag}${id}${cls}${attrs}>${this.innerHTML}</${tag}>`;
  }

  appendChild(child) {
    child.parentElement = this;
    this.children.push(child);
    return child;
  }

  cloneNode() {
    const copy = new FakeElement(this.tagName, {
      id: this.id,
      className: this.className,
      attributes: { ...this.attributes },
      innerHTML: this.innerHTML,
      rect: this._rect,
    });
    return copy;
  }

  getAttribute(name) {
    // id / class 在真实 DOM 里也是属性，这里补上让选择器能匹配
    if (name === 'id') return this.id || null;
    if (name === 'class') return this.className || null;
    return Object.prototype.hasOwnProperty.call(this.attributes, name)
      ? this.attributes[name]
      : null;
  }

  hasAttribute(name) {
    if (name === 'id') return !!this.id;
    if (name === 'class') return !!this.className;
    return Object.prototype.hasOwnProperty.call(this.attributes, name);
  }

  setAttribute(name, value) {
    this.attributes[name] = value;
  }

  matches(selector) {
    return selector
      .split(',')
      .map((part) => part.trim())
      .filter(Boolean)
      .some((part) => matchesSimple(this, part));
  }

  closest(selector) {
    let node = this;
    while (node) {
      if (node.matches && node.matches(selector)) return node;
      node = node.parentElement;
    }
    return null;
  }

  querySelectorAll(selector) {
    const out = [];
    const walk = (node) => {
      for (const child of node.children) {
        if (child.matches && child.matches(selector)) out.push(child);
        walk(child);
      }
    };
    walk(this);
    return out;
  }

  querySelector(selector) {
    return this.querySelectorAll(selector)[0] ?? null;
  }

  getBoundingClientRect() {
    return this._rect;
  }

  getClientRects() {
    return [this._rect];
  }

  contains(node) {
    let current = node;
    while (current) {
      if (current === this) return true;
      current = current.parentElement;
    }
    return false;
  }

  addEventListener(type, fn) {
    if (!this.listeners.has(type)) this.listeners.set(type, []);
    this.listeners.get(type).push(fn);
  }

  dispatch(type, event) {
    for (const fn of this.listeners.get(type) ?? []) fn(event);
  }

  scrollTo(options) {
    if (options && typeof options === 'object') {
      if (typeof options.left === 'number') this.scrollLeft = options.left;
      if (typeof options.top === 'number') this.scrollTop = options.top;
    }
    bodyScrollCalls.push({ left: this.scrollLeft, top: this.scrollTop });
  }
}

function matchesSimple(el, simple) {
  if (!simple) return false;
  if (simple === '*') return true;

  const tagMatch = /^([a-zA-Z][\w-]*)/.exec(simple);
  if (tagMatch) {
    if (el.tagName.toLowerCase() !== tagMatch[1].toLowerCase()) return false;
    simple = simple.slice(tagMatch[0].length);
  }

  for (const m of simple.matchAll(/\.([\w-]+)/g)) {
    if (!el.classList.contains(m[1])) return false;
  }
  for (const m of simple.matchAll(/#([\w-]+)/g)) {
    if (el.id !== m[1]) return false;
  }
  for (const m of simple.matchAll(/\[([\w:-]+)(?:="([^"]*)")?\]/g)) {
    if (!el.hasAttribute(m[1])) return false;
    if (m[2] !== undefined && el.getAttribute(m[1]) !== m[2]) return false;
  }
  return true;
}

const body = new FakeElement('body', {
  rect: rect(0, 0, 400, 600),
  clientWidth: 400,
  clientHeight: 600,
  // 3 列：3×400 + 2×128 = 1456
  scrollWidth: 1456,
  scrollHeight: 600,
});
const html = new FakeElement('html', {
  rect: rect(0, 0, 400, 600),
  clientWidth: 400,
  clientHeight: 600,
});
body.parentElement = html;

const paragraph = new FakeElement('p', {
  id: 'p1',
  rect: rect(0, 10, 380, 90),
});
paragraph.parentElement = body;

const footnoteTarget = new FakeElement('aside', {
  id: 'fn1',
  rect: rect(0, 300, 200, 40),
  innerHTML: '<p>脚注 <strong>正文</strong> &amp; 说明</p>',
});
footnoteTarget.parentElement = body;

// 第 2 列的锚点：getBoundingClientRect().left = 528（不是当前视口）
const section2 = new FakeElement('h2', {
  id: 'sec2',
  rect: rect(528, 10, 380, 60),
});
section2.parentElement = body;

// 六种脚注形态的测试样本 ───────────────────────────── 全部放在 y ≥ 300，避免影响前面那些用 (5,6)/(50,60) 的点击用例。

// 形态 A：掌阅 <img zy-footnote="...">
const zyImg = new FakeElement('img', {
  attributes: { 'zy-footnote': '掌阅脚注内容' },
  rect: rect(10, 320, 20, 20),
});
zyImg.parentElement = body;

// 形态 B：多看 <img class="duokan-footnote" alt="...">
const duokanImg = new FakeElement('img', {
  className: 'duokan-footnote',
  attributes: { alt: '多看脚注' },
  rect: rect(10, 360, 20, 20),
});
duokanImg.parentElement = body;

// 形态 E：EPUB3 <a epub:type="noteref" href="#fn1">
const noteref = new FakeElement('a', {
  attributes: { 'epub:type': 'noteref', href: '#fn1' },
  rect: rect(10, 400, 12, 16),
});
noteref.parentElement = body;

// 形态 D：只有 title
const titleOnly = new FakeElement('a', {
  attributes: { title: '标题脚注', href: '#' },
  rect: rect(10, 440, 12, 16),
});
titleOnly.parentElement = body;

// 形态 F：青空文库
const aozora = new FakeElement('span', {
  className: 'notes',
  innerHTML: '［＃傍点］',
  rect: rect(10, 480, 120, 16),
});
aozora.parentElement = body;

// 形态 C：多看 <note> + <aside> 按序号配对
const noteGroup = new FakeElement('note', { rect: rect(0, 520, 380, 80) });
noteGroup.parentElement = body;
const duokanRef = new FakeElement('a', {
  className: 'duokan-footnote',
  attributes: { 'epub:type': 'noteref' },
  rect: rect(10, 530, 20, 20),
});
const pairedAside = new FakeElement('aside', {
  id: 'noteA',
  innerHTML: '多看配对脚注',
});
noteGroup.appendChild(duokanRef);
noteGroup.appendChild(pairedAside);

// 优先级冲突：青空文库的大范围 + 叠在上面的 noteref
const aozoraBig = new FakeElement('span', {
  className: 'notes',
  innerHTML: '青空文库大范围注记',
  rect: rect(300, 320, 160, 20),
});
aozoraBig.parentElement = body;
const noterefOverlap = new FakeElement('a', {
  attributes: { 'epub:type': 'noteref', href: '#fn1' },
  rect: rect(340, 320, 12, 16),
});
noterefOverlap.parentElement = body;

// 最近距离：两个 noteref 相距 20px，点击点更靠近右边那个
const secondFootnote = new FakeElement('aside', {
  id: 'fn2',
  innerHTML: '第二条脚注',
});
secondFootnote.parentElement = body;

const near1 = new FakeElement('a', {
  attributes: { 'epub:type': 'noteref', href: '#fn1' },
  rect: rect(200, 400, 10, 10),
});
near1.parentElement = body;
const near2 = new FakeElement('a', {
  attributes: { 'epub:type': 'noteref', href: '#fn2' },
  rect: rect(230, 400, 10, 10),
});
near2.parentElement = body;

// 普通外链（用来验证「脚注 > 链接」的顺序）
const httpLink = new FakeElement('a', {
  attributes: { href: 'https://example.com/a' },
  rect: rect(10, 660, 80, 16),
});
httpLink.parentElement = body;

const allElements = [
  paragraph,
  footnoteTarget,
  secondFootnote,
  section2,
  zyImg,
  duokanImg,
  noteref,
  titleOnly,
  aozora,
  noteGroup,
  duokanRef,
  aozoraBig,
  noterefOverlap,
  near1,
  near2,
  httpLink,
];
const byId = new Map(allElements.filter((e) => e.id).map((e) => [e.id, e]));

const documentListeners = new Map();
const windowListeners = new Map();

let pointHit = null;
const bodyScrollCalls = [];
const logs = [];
const bridgeCalls = [];

const documentStub = {
  documentElement: html,
  body,
  baseURI: 'epub://localhost/book/HASH/OEBPS/ch1.xhtml',
  addEventListener(type, fn) {
    if (!documentListeners.has(type)) documentListeners.set(type, []);
    documentListeners.get(type).push(fn);
  },
  getElementById(id) {
    return byId.get(id) ?? null;
  },
  getElementsByName(name) {
    return allElements.filter((e) => e.name === name);
  },
  querySelectorAll(selector) {
    return allElements.filter(
      (element) => body.contains(element) && element.matches(selector),
    );
  },
  querySelector(selector) {
    return this.querySelectorAll(selector)[0] ?? null;
  },
  createElement(tag) {
    return new FakeElement(tag);
  },
  elementFromPoint() {
    return pointHit;
  },
};

function dispatchDocument(type, event) {
  for (const fn of documentListeners.get(type) ?? []) fn(event);
}

function dispatchWindow(type, event) {
  for (const fn of windowListeners.get(type) ?? []) fn(event);
}

function fireClick(target, x = 40, y = 60) {
  const event = {
    target,
    clientX: x,
    clientY: y,
    defaultPrevented: false,
    preventDefault() {
      this.defaultPrevented = true;
    },
  };
  dispatchDocument('click', event);
  return event;
}

function fireTouchStart(target, x, y) {
  dispatchDocument('touchstart', {
    target,
    touches: [{ clientX: x, clientY: y }],
  });
}

function fireTouchMove(x, y) {
  dispatchDocument('touchmove', { touches: [{ clientX: x, clientY: y }] });
}

function fireTouchEnd() {
  dispatchDocument('touchend', {});
}

const windowStub = {
  innerWidth: 400,
  innerHeight: 600,
  addEventListener(type, fn) {
    if (!windowListeners.has(type)) windowListeners.set(type, []);
    windowListeners.get(type).push(fn);
  },
  requestAnimationFrame(fn) {
    return setTimeout(fn, 0);
  },
  setTimeout,
  clearTimeout,
  scrollTo() {},
  flutter_inappwebview: {
    callHandler(name, ...args) {
      bridgeCalls.push({ name, args });
    },
  },
};

const sandbox = {
  window: windowStub,
  document: documentStub,
  console: {
    log(...args) {
      logs.push(args.join(' '));
    },
    warn(...args) {
      logs.push(args.join(' '));
    },
  },
  setTimeout,
  clearTimeout,
  Date,
  Math,
  JSON,
  Number,
  String,
  Array,
  Object,
  Promise,
  isFinite,
  decodeURIComponent,
  encodeURIComponent,
};

sandbox.globalThis = sandbox;
vm.createContext(sandbox);
vm.runInContext(controllerJs, sandbox, { filename: 'reader_controller.js' });

const api = windowStub.readerApi;
const bridge = windowStub.FlutterBridge;

const tick = (ms = 40) => new Promise((resolve) => setTimeout(resolve, ms));
const clearCalls = () => {
  bridgeCalls.length = 0;
};
const named = (name) => bridgeCalls.filter((call) => call.name === name);
const last = (name) => named(name).at(-1);
const argsOf = (name) => last(name)?.args ?? [];

// 让分页配置有真实尺寸：3 页
const baseConfig = {
  surfaceColor: '#FBF8F3',
  textColor: '#2B2B2B',
  fontSize: 18,
  zoom: 1.0,
  safeWidth: 400,
  safeHeight: 600,
  padTop: 24,
  padLeft: 20,
  columnGap: 128,
  // 排版细节
  lineHeight: 1.8,
  paragraphSpacing: 0.9,
  textIndent: 2,
  textAlign: 'justify',
  fontFamily: '',
};

const asyncCases = [];
function test(name, fn) {
  asyncCases.push([name, fn]);
}

// 协议表面
console.log('\n协议表面');

assert(typeof bridge === 'object' && bridge, 'FlutterBridge 未注入');
assert(typeof api === 'object' && api, 'window.readerApi 未注入');

const uplinkNames = [
  'onViewportResize',
  'onPageCountReady',
  'onPageChanged',
  'onScrollAnchors',
  'onTap',
  'onLinkTap',
  'onFootnoteTap',
  'onImageLongPress',
  'onSwipe',
  'onEventFinished',
];
for (const name of uplinkNames) {
  assert(typeof bridge[name] === 'function', `缺少 FlutterBridge.${name}`);
}
console.log(`  ✓ FlutterBridge 暴露 ${uplinkNames.length} 个上行发送器`);

const downlinkNames = [
  'init',
  'jumpToPage',
  'waitForRender',
  'updateTheme',
  'checkTapElementAt',
  'reportState',
  'restoreScrollPosition',
  'setAnchors',
  'scrollToAnchor',
  'extractExcerptAtAnchor',
  'debugPagination',
  'debugInteraction',
  'ping',
];
for (const name of downlinkNames) {
  assert(typeof api[name] === 'function', `缺少 readerApi.${name}`);
}
console.log(`  ✓ window.readerApi 暴露 ${downlinkNames.length} 个下行方法`);

assert(
  logs.some((line) => line.includes('控制器已注入')),
  '没有看到 [readerApi] 控制器已注入',
);
console.log('  ✓ 控制器注入后打日志');

// 异步用例
test('updateTheme 写入分页变量，并在双 rAF 后上报 3 页', async () => {
  clearCalls();
  api.updateTheme(101, baseConfig);
  await tick(80);

  equal(html.style['--reader-safe-width'], '400px', '--reader-safe-width');
  equal(html.style['--reader-safe-height'], '600px', '--reader-safe-height');
  equal(html.style['--reader-column-gap'], '128px', '--reader-column-gap');
  equal(html.style['--reader-pad-top'], '24px', '--reader-pad-top');
  equal(html.style['--reader-pad-left'], '20px', '--reader-pad-left');
  equal(html.style['--reader-zoom'], 1, '--reader-zoom');
  equal(html.style['--reader-font-size'], '18px', '--reader-font-size');
  equal(html.style['--reader-line-height'], '1.8', '--reader-line-height');
  equal(html.style['--reader-para-spacing'], '0.9em', '--reader-para-spacing');
  equal(html.style['--reader-text-indent'], '2em', '--reader-text-indent');
  equal(html.style['--reader-text-align'], 'justify', '--reader-text-align');
  equal(argsOf('onPageCountReady'), [3], 'onPageCountReady');
  equal(argsOf('onPageChanged'), [0], 'onPageChanged');
  equal(argsOf('onEventFinished'), [101], 'onEventFinished');
});

test('改字号只改变量、不写内联 fontSize（否则 zoom 失效）', async () => {
  clearCalls();
  api.updateTheme(111, { ...baseConfig, zoom: 1.5 });
  await tick(80);

  equal(html.style['--reader-zoom'], 1.5, '--reader-zoom 应更新到 1.5');
  // 字号交给 CSS 的 calc(基准 × zoom)：一旦这里写了内联 px，缩放就变成「重新分页但字没变大」。
  assert(!body.style.fontSize, 'body 不应有内联 fontSize');
  equal(argsOf('onEventFinished'), [111], 'onEventFinished');

  // 复位，后面的用例继续用 1.0
  api.updateTheme(112, baseConfig);
  await tick(80);
});

test('jumpToPage 滚到第 3 页并上报真实页码', async () => {
  clearCalls();
  bodyScrollCalls.length = 0;
  api.jumpToPage(102, 2);
  await tick(80);

  equal(body.scrollLeft, 1056, 'scrollLeft = 2 × (400+128)');
  equal(argsOf('onPageChanged'), [2], 'onPageChanged');
  equal(argsOf('onEventFinished'), [102], 'onEventFinished');
});

test('jumpToPage 对越界页号做 clamp', async () => {
  clearCalls();
  body.scrollLeft = 0;
  api.jumpToPage(103, 99);
  await tick(80);
  equal(body.scrollLeft, 1056, '99 应夹到最后一页');
  equal(argsOf('onPageChanged'), [2], 'onPageChanged');

  clearCalls();
  body.scrollLeft = 1056;
  api.jumpToPage(104, -5);
  await tick(80);
  equal(body.scrollLeft, 0, '-5 应夹到第 0 页');
  equal(argsOf('onPageChanged'), [0], 'onPageChanged');
});

test('reportState 在布局稳定后上报页数/页码/锚点', async () => {
  clearCalls();
  api.reportState(105);
  await tick(120);

  equal(argsOf('onPageCountReady'), [3], 'onPageCountReady');
  equal(argsOf('onPageChanged'), [0], 'onPageChanged');
  assert(
    argsOf('onScrollAnchors')[0].includes('p1'),
    'onScrollAnchors 应包含视口内的 p1',
  );
  equal(argsOf('onEventFinished'), [105], 'onEventFinished');
});

test('restoreScrollPosition 按比例恢复并 clamp 到最后一页', async () => {
  clearCalls();
  body.scrollLeft = 0;
  api.restoreScrollPosition(106, 0.5);
  await tick(80);
  equal(body.scrollLeft, 1056, '0.5 × 3 = 1.5 → round 2');
  equal(argsOf('onPageChanged'), [2], 'onPageChanged');

  clearCalls();
  api.restoreScrollPosition(107, 1.0);
  await tick(80);
  equal(body.scrollLeft, 1056, 'ratio=1.0 应夹到最后一页');
  equal(argsOf('onPageChanged'), [2], 'onPageChanged');
});

test('waitForRender 等两帧后回 token', async () => {
  clearCalls();
  api.waitForRender(108);
  await tick(80);
  equal(argsOf('onEventFinished'), [108], 'onEventFinished');
});

test('ping 打日志并回 token', async () => {
  clearCalls();
  api.ping(109, 'hello "pagination" \\ ok');
  await tick(80);
  assert(
    logs.some((line) => line.includes('ping: hello "pagination" \\ ok')),
    'ping 日志不完整',
  );
  equal(argsOf('onEventFinished'), [109], 'onEventFinished');
});

test('debugPagination 输出几何数字', () => {
  logs.length = 0;
  api.debugPagination();
  assert(
    logs.some((line) => line.includes('[pagination]')),
    '没有输出 [pagination] 日志',
  );
});

test('jumpToPage(-1) 是哨兵调用', async () => {
  clearCalls();
  api.jumpToPage(-1, 0);
  await tick(80);
  equal(argsOf('onEventFinished'), [-1], 'onEventFinished');
});

// 目录锚点 / 高亮
test('setAnchors 只上报目录锚点（50px 阈值）', async () => {
  clearCalls();
  body.scrollLeft = 0;
  api.setAnchors(['p1', 'fn1']);
  await tick(100);

  const anchors = argsOf('onScrollAnchors')[0] || [];
  assert(anchors.includes('p1'), '当前列应命中 p1');
  assert(anchors.includes('fn1'), '当前列应命中 fn1');
  assert(!anchors.includes('sec2'), '第 2 列的锚点不应被上报');
});

test('scrollToAnchor 跳到锚点所在列', async () => {
  clearCalls();
  body.scrollLeft = 0;
  api.scrollToAnchor(201, 'sec2');
  await tick(100);

  equal(body.scrollLeft, 528, 'sec2 在 528px 处 → 第 2 列');
  equal(argsOf('onPageChanged'), [1], 'onPageChanged');
  equal(argsOf('onEventFinished'), [201], 'onEventFinished');

  // 锚点不存在：退化为第 0 页，不卡住
  clearCalls();
  body.scrollLeft = 528;
  api.scrollToAnchor(202, 'missing-anchor');
  await tick(100);
  equal(body.scrollLeft, 0, '缺失锚点回到第 0 页');
  equal(argsOf('onEventFinished'), [202], 'onEventFinished');
});

// body 滚动监听
test('用户滚到第 2 页时 onPageChanged(1)，重复滚动不重复上报', async () => {
  clearCalls();
  body.scrollLeft = 528; // (400+128)
  body.dispatch('scroll', {});
  await tick(240);
  equal(argsOf('onPageChanged'), [1], 'onPageChanged');

  clearCalls();
  body.dispatch('scroll', {});
  await tick(240);
  equal(named('onPageChanged').length, 0, '页码没变不应重复上报');
});

// 命中判定
test('点到空白 → onTap(x, y)', () => {
  clearCalls();
  pointHit = new FakeElement('div');
  pointHit.parentElement = body;
  api.checkTapElementAt(12, 34);
  equal(argsOf('onTap'), [12, 34], 'onTap');
});

test('点到书内链接 → onLinkTap(绝对 URL, x, y)', () => {
  clearCalls();
  const anchor = new FakeElement('a', {
    attributes: {
      href: 'epub://localhost/book/HASH/OEBPS/ch2.xhtml#top',
    },
  });
  anchor.parentElement = body;
  pointHit = anchor;
  api.checkTapElementAt(10, 20);
  equal(
    argsOf('onLinkTap'),
    ['epub://localhost/book/HASH/OEBPS/ch2.xhtml#top', 10, 20],
    'onLinkTap',
  );
});

test('页面控件（button 等）不抢点击', () => {
  clearCalls();
  const button = new FakeElement('button');
  button.parentElement = body;
  pointHit = button;
  api.checkTapElementAt(5, 6);
  equal(bridgeCalls.length, 0, '不该有任何上行事件');
});

// 脚注索引与命中 ───────────────────── 索引是「一次性建成」的，所以先触发一次 reportState 把树建好。
async function rebuildInteractionIndex() {
  body.scrollLeft = 0;
  body.scrollTop = 0;
  clearCalls();
  api.reportState(900);
  await tick(90);
}

test('索引建立：六种脚注形态都能被扫到', async () => {
  await rebuildInteractionIndex();
  logs.length = 0;
  api.debugInteraction();
  const line = logs.find((l) => l.includes('[interaction]')) ?? '';
  assert(
    /\[interaction\]\s+([1-9]\d*)\s+条/.test(line),
    `索引条目数应为正数，实际日志：${line}`,
  );
});

test('形态 A：img[zy-footnote] → 优先级 2 + 属性内容', async () => {
  await rebuildInteractionIndex();
  clearCalls();
  pointHit = null;
  api.checkTapElementAt(20, 330);
  equal(argsOf('onFootnoteTap')[0], '<div>掌阅脚注内容</div>', '脚注内容');
});

test('形态 B：img.duokan-footnote → 用 alt 当内容', async () => {
  await rebuildInteractionIndex();
  clearCalls();
  pointHit = null;
  api.checkTapElementAt(20, 370);
  equal(argsOf('onFootnoteTap')[0], '<div>多看脚注</div>', '脚注内容');
});

test('形态 E：epub:type=noteref → 去文档里按 #id 挖 aside', async () => {
  await rebuildInteractionIndex();
  clearCalls();
  pointHit = null;
  api.checkTapElementAt(16, 408);
  const html = argsOf('onFootnoteTap')[0] ?? '';
  assert(html.includes('脚注'), `应拿到 aside 内容，实际：${html}`);
  assert(html.includes('<aside'), '应保留 aside 结构，而不是只取 innerHTML');
});

test('形态 D：只有 title 的 <a> → 用 title 当内容', async () => {
  await rebuildInteractionIndex();
  clearCalls();
  pointHit = null;
  api.checkTapElementAt(16, 448);
  const html = argsOf('onFootnoteTap')[0] ?? '';
  assert(html.includes('标题脚注'), `实际：${html}`);
});

test('形态 F：青空文库 span.notes → 优先级 1', async () => {
  await rebuildInteractionIndex();
  clearCalls();
  pointHit = null;
  api.checkTapElementAt(60, 488);
  const html = argsOf('onFootnoteTap')[0] ?? '';
  assert(html.includes('［＃傍点］'), `实际：${html}`);
});

test('形态 C：多看 note + aside 按序号配对', async () => {
  await rebuildInteractionIndex();
  clearCalls();
  pointHit = null;
  api.checkTapElementAt(20, 540);
  const html = argsOf('onFootnoteTap')[0] ?? '';
  assert(html.includes('多看配对脚注'), `实际：${html}`);
});

test('20px 容错：点在标记外 5px 也能命中', async () => {
  await rebuildInteractionIndex();
  clearCalls();
  pointHit = null;
  // zyImg 的矩形是 (10,320,20,20)，点在它下方 5px
  api.checkTapElementAt(20, 345);
  equal(named('onFootnoteTap').length, 1, '应命中脚注');
});

test('优先级：青空文库大范围不抢 noteref 的点击', async () => {
  await rebuildInteractionIndex();
  clearCalls();
  pointHit = null;
  // (346,326) 同时在 aozoraBig（优先级 1）与 noterefOverlap（优先级 3）附近
  api.checkTapElementAt(346, 326);
  const html = argsOf('onFootnoteTap')[0] ?? '';
  assert(html.includes('脚注'), `应按优先级取 noteref，实际：${html}`);
});

test('最近距离：同一优先级里选更近的那个', async () => {
  await rebuildInteractionIndex();
  clearCalls();
  pointHit = null;
  // near1(200..210) / near2(230..240)，点在 225 更靠近 near2
  api.checkTapElementAt(225, 405);
  const html = argsOf('onFootnoteTap')[0] ?? '';
  assert(html.includes('第二条脚注'), `应命中更近的 near2，实际：${html}`);
});

test('顺序：脚注优先于链接（同一个 <a> 只发 onFootnoteTap）', async () => {
  await rebuildInteractionIndex();
  clearCalls();
  // noteref 本身就是 <a href="#fn1">：elementFromPoint 也会把它当链接
  pointHit = noteref;
  api.checkTapElementAt(16, 408);
  equal(named('onFootnoteTap').length, 1, '应发 onFootnoteTap');
  equal(named('onLinkTap').length, 0, '不该再发 onLinkTap');
  equal(named('onTap').length, 0, '不该再发 onTap');
});

test('顺序：没有脚注时普通外链走 onLinkTap', async () => {
  await rebuildInteractionIndex();
  clearCalls();
  pointHit = httpLink;
  api.checkTapElementAt(20, 668);
  equal(argsOf('onLinkTap')[0], 'https://example.com/a', 'onLinkTap');
});

// 文档点击监听
test('点空白 → onTap', () => {
  clearCalls();
  const div = new FakeElement('div');
  div.parentElement = body;
  pointHit = div;
  const event = fireClick(div, 30, 40);
  equal(event.defaultPrevented, false, '空白点击不该 preventDefault');
  equal(argsOf('onTap'), [30, 40], 'onTap');
});

test('点链接 → 拦下原生导航 + onLinkTap', () => {
  clearCalls();
  const anchor = new FakeElement('a', {
    attributes: { href: 'https://example.com/a' },
  });
  anchor.parentElement = body;
  pointHit = anchor;
  const event = fireClick(anchor, 50, 60);
  equal(event.defaultPrevented, true, '链接必须 preventDefault');
  equal(argsOf('onLinkTap')[0], 'https://example.com/a', 'onLinkTap');
});

test('点脚注 → 拦下原生导航 + onFootnoteTap 只发一次', async () => {
  await rebuildInteractionIndex();
  clearCalls();
  pointHit = noteref;
  // noteref 的矩形是 (10,400,12,16)，点它的中心
  const event = fireClick(noteref, 16, 408);
  equal(event.defaultPrevented, true, '脚注必须 preventDefault');
  equal(named('onFootnoteTap').length, 1, 'onFootnoteTap 只发一次');
  equal(named('onLinkTap').length, 0, '脚注不该再走链接');
});

test('点章内锚点 → 放行浏览器原生滚动', () => {
  clearCalls();
  const anchor = new FakeElement('a', { attributes: { href: '#p1' } });
  anchor.parentElement = body;
  pointHit = anchor;
  const event = fireClick(anchor, 50, 60);
  equal(event.defaultPrevented, false, '章内锚点不该 preventDefault');
  equal(named('onLinkTap').length, 0, '不该发 onLinkTap');
});

test('javascript: 链接被禁掉', () => {
  clearCalls();
  const anchor = new FakeElement('a', {
    attributes: { href: 'javascript:alert(1)' },
  });
  anchor.parentElement = body;
  pointHit = anchor;
  const event = fireClick(anchor, 50, 60);
  equal(event.defaultPrevented, true, '必须 preventDefault');
  equal(bridgeCalls.length, 0, '不该发任何事件');
});

// 长按 / 横滑
test('长按图片上报并吞掉后续 click', async () => {
  clearCalls();
  const image = new FakeElement('img', {
    rect: rect(10, 20, 100, 80),
    src: 'epub://localhost/book/HASH/OEBPS/Images/1.jpg',
  });
  image.parentElement = body;
  pointHit = image;

  fireTouchStart(image, 20, 30);
  await tick(560);

  equal(
    argsOf('onImageLongPress'),
    ['epub://localhost/book/HASH/OEBPS/Images/1.jpg', 10, 20, 100, 80],
    'onImageLongPress',
  );

  fireTouchEnd();
  const before = named('onTap').length;
  const event = fireClick(image, 20, 30);
  equal(event.defaultPrevented, true, '长按后的 click 应被吞掉');
  equal(named('onTap').length, before, '不应产生 onTap');
});

test('快速左滑 → onSwipe(负速度)，后续 click 被吞掉', async () => {
  clearCalls();
  const image = new FakeElement('img', { rect: rect(0, 0, 100, 100) });
  image.parentElement = body;
  pointHit = image;

  fireTouchStart(image, 300, 100);
  await tick(20);
  fireTouchMove(100, 105);
  await tick(30);
  fireTouchEnd();

  const swipe = argsOf('onSwipe')[0];
  assert(
    typeof swipe === 'number' && swipe < -200,
    `onSwipe 速度应 < -200，实际 ${swipe}`,
  );
  equal(named('onImageLongPress').length, 0, '滑动不该触发长按');

  const before = named('onTap').length;
  const event = fireClick(image, 100, 105);
  equal(event.defaultPrevented, true, '滑动后的 click 应被吞掉');
  equal(named('onTap').length, before, '不应产生 onTap');
});

test('慢速拖动不翻页', async () => {
  clearCalls();
  const image = new FakeElement('img', { rect: rect(0, 0, 100, 100) });
  image.parentElement = body;
  pointHit = image;

  fireTouchStart(image, 300, 100);
  fireTouchMove(200, 100);
  await tick(700);
  fireTouchEnd();

  equal(named('onSwipe').length, 0, '慢拖不应触发 onSwipe');
});

// 视口变化
test('resize 去抖 120ms 后只上报一次 onViewportResize', async () => {
  clearCalls();
  windowStub.innerWidth = 500;
  windowStub.innerHeight = 700;
  dispatchWindow('resize', {});
  await tick(40);
  equal(named('onViewportResize').length, 0, '去抖期间不该上报');
  await tick(140);
  equal(named('onViewportResize').length, 1, '去抖后应上报一次');
});

// 书签摘录
test('extractExcerptAtAnchor 取锚点文本并压缩空白', () => {
  const original = paragraph.innerHTML;
  paragraph.innerHTML = '第一段\n   文本   第二句';

  equal(
    api.extractExcerptAtAnchor('p1', 120),
    '第一段 文本 第二句',
    '连续空白应压成一个空格',
  );
  equal(api.extractExcerptAtAnchor('missing', 120), '', '不存在的锚点返回空串');
  equal(api.extractExcerptAtAnchor('', 120), '', '空锚点返回空串');

  paragraph.innerHTML = original;
});

test('extractExcerptAtAnchor 超长时截断并加省略号', () => {
  const original = paragraph.innerHTML;
  paragraph.innerHTML = '一二三四五六七八九十';

  equal(api.extractExcerptAtAnchor('p1', 5), '一二三四五…', '超长应截断');

  paragraph.innerHTML = original;
});

// 排版细节
test('排版细节：0 也要写入（不能用 truthy 判断）', async () => {
  clearCalls();
  api.updateTheme(113, {
    ...baseConfig,
    textIndent: 0,
    paragraphSpacing: 0,
  });
  await tick(80);

  equal(html.style['--reader-text-indent'], '0em', '缩进 0 应写入');
  equal(html.style['--reader-para-spacing'], '0em', '段距 0 应写入');

  api.updateTheme(114, baseConfig);
  await tick(80);
});

test('字体：空串表示系统默认，不覆盖变量', async () => {
  html.style['--reader-font-family'] = 'KEEP';
  api.updateTheme(115, { ...baseConfig, fontFamily: '' });
  await tick(80);
  equal(html.style['--reader-font-family'], 'KEEP', '空串不应覆盖');

  api.updateTheme(116, { ...baseConfig, fontFamily: '"SimSun", serif' });
  await tick(80);
  equal(
    html.style['--reader-font-family'],
    '"SimSun", serif',
    '非空字体栈应写入',
  );
});

// 统一跑异步用例
console.log('\n异步链路（分页 / token / 手势）');
for (const [name, fn] of asyncCases) {
  try {
    await fn();
    console.log(`  ✓ ${name}`);
  } catch (e) {
    failures.push(`${name}: ${e.message}`);
    console.log(`  ✗ ${name}\n    ${e.message}`);
  }
}

// 汇总
console.log('');
if (failures.length > 0) {
  console.error(`✗ ${failures.length} 项失败：`);
  for (const failure of failures) console.error(`  - ${failure}`);
  process.exitCode = 1;
} else {
  console.log('✓ 注入脚本行为校验全部通过');
}
