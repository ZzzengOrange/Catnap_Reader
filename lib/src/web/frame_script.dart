// Stage 2 父页控制器：骨架页里唯一执行的 JS。
//
// 与 `reader_script.dart`（旧单文档控制器）的差别：
// - 挂载点是 `window.frameApi`（不是 `window.readerApi`）；
// - 操作对象是 iframe 的 `contentDocument`（不是主文档）；
// - 每个异步方法收 `token`，完成后 `FlutterBridge.onEventFinished(token)` 回执。
//
// 与 Stage 2.0 探针 `kProbeJs` 的差别：
// - 探针是验证（只算 pageCount 放结果里、靠 callAsyncJavaScript 返回值）；
// - 本脚本是生产（token 回执 + 主动 `onPageCountReady/onPageChanged` 上报分页就绪）。
//
// 刻意不暴露：onTap / onLinkTap / onFootnoteTap / onImageLongPress / onSwipe /
// onViewportResize —— 手势在 Flutter GestureDetector 层，视口在 LayoutBuilder 层，
// 都不再经 JS 桥（Stage 3 的命中判定会补 `checkTapElementAt` 的实际实现）。

const String kFrameControllerJs = r'''
(function () {
  'use strict';

  // ⚠️ Stage 2 卡点提示（交接给后续接手者）：
  // 本脚本本身经真机 CDP 手动验证是**正确**的：手动调 「init(cfg, css)」 再 「loadFrame」
  // 能正确注入 CSS、得到一屏一列。当前失败在 Dart 侧 「FrameApi.init」 通过
  // 「evaluateJavascript」 传 6KB CSS 时初始化没有生效（见 frame_api.dart 的 init 注释；
  // 注意返回 0 也可能是 JS 抛异常/API 不存在，不能直接断定 css 为空）。
  // 因此排查重点在传输通道与初始化时序，不在本文件逻辑。

  var NS = 'http://www.w3.org/1999/xhtml';
  var COLUMN_GAP = 0; // 与 Dart 侧 kColumnGap 一致：翻页步长 = 一屏宽

  var cfg = {
    surfaceColor: '#FBF8F3',
    textColor: '#2B2B2B',
    safeWidth: 0,
    safeHeight: 0,
    padTop: 0,
    padLeft: 0,
    columnGap: 0,
    zoom: 1,
    fontSize: 18,
    lineHeight: 1.8,
    paragraphSpacing: 0.9,
    textIndent: 2,
    textAlign: 'justify',
    fontFamily: ''
  };
  var cssText = '';
  var currentAnchors = [];
  var gen = 0;
  // 每个槽位独立代数：三帧并行加载时共用 gen 会让后启动的加载
  // 让先启动的 onload 判定失效（myGen !== gen），promise 永不 resolve。
  var genBySlot = {};

  // 槽位：prev / curr / next / temp。三帧轮播靠改 id + CSS 的 z-index/opacity 完成，
  // 不搬 DOM、不重新加载（铁律 5）。frame-curr 一直是唯一可见、唯一上报页数的槽。
  function frameOf(slot) { return document.getElementById('frame-' + (slot || 'curr')); }
  function frame() { return frameOf('curr'); }
  function childDoc() { try { return frame().contentDocument; } catch (e) { return null; } }
  function childWin() { try { return frame().contentWindow; } catch (e) { return null; } }
  function docOf(slot) {
    try { var f = frameOf(slot); return f ? f.contentDocument : null; } catch (e) { return null; }
  }
  function winOf(slot) {
    try { var f = frameOf(slot); return f ? f.contentWindow : null; } catch (e) { return null; }
  }

  function firstTag(d, tag) {
    if (!d || !d.getElementsByTagName) return null;
    var list = d.getElementsByTagName(tag);
    return (list && list.length) ? list[0] : null;
  }
  function bodyOf(d) { return d ? (d.body || firstTag(d, 'body')) : null; }
  function rootOf(d) { return d ? d.documentElement : null; }

  function makeStyle(d) {
    var el = null;
    try { if (d.createElementNS) el = d.createElementNS(NS, 'style'); } catch (e) {}
    if (!el) { try { el = d.createElement('style'); } catch (e2) {} }
    return el;
  }
  function findStyle(d, id) {
    var list = (d && d.getElementsByTagName) ? d.getElementsByTagName('style') : null;
    for (var i = 0; list && i < list.length; i++) {
      if (list[i].getAttribute && list[i].getAttribute('id') === id) return list[i];
    }
    return null;
  }
  // 幂等注入：同 id 的 style 只留一份（重载章节时靠它避免重复追加）
  function injectCss(d, id, text) {
    var el = findStyle(d, id);
    if (!el) {
      el = makeStyle(d);
      if (!el) return null;
      el.setAttribute('id', id);
      var host = firstTag(d, 'head') || rootOf(d);
      if (!host) return null;
      host.appendChild(el);
    }
    el.textContent = text;
    // Stage 4A-⑤ 样式自愈：书内 CSS 可能把 style 挤出 head 或覆盖顺序，
    // 每次注入后把这两个 style 移到 head 末尾，保证优先级稳定。
    try {
      var head = firstTag(d, 'head') || rootOf(d);
      if (head && head.lastElementChild !== el) head.appendChild(el);
    } catch (e) {}
    return el;
  }

  // 父页内联的 CSS 副本（骨架里 <template id="reader-frame-base">）。
  // 方案 A：CSS 不进 evaluateJavascript 参数，绕开长字符串传输/转义问题。
  // 注意：template 的子节点存在 content 片段里，元素自身的 textContent 恒为空串，
  // 必须读 content.textContent（2026-12-06 实测踩坑）。
  function parentBaseCss() {
    try {
      var el = document.getElementById('reader-frame-base');
      if (!el) return '';
      var tpl = el.content ? el.content.textContent : el.textContent;
      return tpl || '';
    } catch (e) {
      return '';
    }
  }

  // ── Stage 4B：降级态（几何失败 / 重排超限）──────────────────────
  // 降级的含义：放弃横向分栏，改成单列纵向滚动。此时"一页"= 一屏。
  // 关键：**滚动容器是 document.scrollingElement（html），不是 body**
  // （实测 body.scrollTop 恒 0，滚不动）。body 只负责取消分栏。
  var degradedMode = false;
  var BODY_DEGRADE_PROPS = [
    ['column-width', 'auto'],
    ['column-count', '1'],
    ['column-fill', 'auto'],
    ['height', 'auto'],
    ['overflow-x', 'hidden']
  ];
  var ROOT_DEGRADE_PROPS = [
    ['overflow-y', 'auto'],
    ['touch-action', 'pan-y'],
    ['scroll-snap-type', 'none']
  ];

  function scrollRoot(d) {
    if (!d) return null;
    return d.scrollingElement || d.documentElement || d.body;
  }

  function applyProps(el, props, flag) {
    if (!el || !el.style) return;
    for (var i = 0; i < props.length; i++) {
      var name = props[i][0];
      if (flag) el.style.setProperty(name, props[i][1], 'important');
      else el.style.removeProperty(name);
    }
  }

  function applyDegraded(flag, slots) {
    degradedMode = !!flag;
    var list = slots || ['curr', 'prev', 'next'];
    for (var s = 0; s < list.length; s++) {
      var d = docOf(list[s]);
      if (!d) continue;
      applyProps(bodyOf(d), BODY_DEGRADE_PROPS, degradedMode);
      applyProps(d.documentElement, ROOT_DEGRADE_PROPS, degradedMode);
    }
    return degradedMode;
  }

  // Stage RTL（方案 B）：RTL 文档里 scrollLeft 以右端为 0、向左为负。
  // 逻辑页号（0=章首）与物理偏移之间用一个符号换算，避免各处散着写。
  function dirSign(d) {
    try {
      var doc = d || childDoc();
      var body = bodyOf(doc);
      if (body && doc.defaultView &&
          doc.defaultView.getComputedStyle(body).direction === 'rtl') {
        return -1;
      }
    } catch (e) {}
    return 1;
  }

  function step() {
    if (degradedMode) {
      var w = childWin();
      return (w && w.innerHeight) ? w.innerHeight : 1;
    }
    return cfg.safeWidth + cfg.columnGap;
  }
  function pageCount(slot) {
    var body = bodyOf(docOf(slot));
    if (!body) return 1;
    var s = step();
    if (s <= 0) return 1;
    var root = scrollRoot(docOf(slot));
    var size = degradedMode
      ? ((root && root.scrollHeight) || body.scrollHeight)
      : body.scrollWidth;
    var c = Math.round(size / s);
    return c >= 1 ? c : 1;
  }
  function pageIndex(slot) {
    var body = bodyOf(docOf(slot));
    if (!body) return 0;
    var s = step();
    if (s <= 0) return 0;
    var root = scrollRoot(docOf(slot));
    // 纵向（降级）与方向无关；横向用符号把"右端为 0"的 RTL 换算成逻辑页。
    var offset = degradedMode
      ? ((root && root.scrollTop) || 0)
      : dirSign(docOf(slot)) * (body.scrollLeft || 0);
    var p = Math.round(offset / s);
    return Math.max(0, Math.min(p, pageCount(slot) - 1));
  }

  function doubleRaf(d) {
    return new Promise(function (resolve) {
      var w = d && d.defaultView;
      if (!w || !w.requestAnimationFrame) { resolve(); return; }
      w.requestAnimationFrame(function () { w.requestAnimationFrame(resolve); });
    });
  }
  function fontsReady(d) {
    return new Promise(function (resolve) {
      if (!d || !d.fonts || !d.fonts.ready) { resolve(); return; }
      var timer = setTimeout(resolve, 600);
      d.fonts.ready.then(function () { clearTimeout(timer); resolve(); });
    });
  }

  // ── Stage 4A：资源就绪门 ──────────────────────────────────────
  // 首次分页必须建立在"字体 + 图片都就绪"的几何上，否则图片迟到会把列高
  // 撑开、页数从小变大，用户看到页码跳变（R4）。封顶 1200ms：
  // 超时也出页数（宁可页数略保守，也不能卡住首屏）。
  var GATE_TIMEOUT_MS = 1200;
  function resourceGate(slot) {
    var d = docOf(slot);
    if (!d) return Promise.resolve('empty');
    return new Promise(function (resolve) {
      var done = false;
      var started = Date.now();
      var timer = setTimeout(function () { finish('timeout'); }, GATE_TIMEOUT_MS);
      function finish(reason) {
        if (done) return;
        done = true;
        clearTimeout(timer);
        try {
          console.log('[gate] ' + slot + ' ' + reason + ' ' + (Date.now() - started) + 'ms');
        } catch (e) {}
        resolve(reason);
      }
      function waitImages() {
        var imgs = null;
        try { imgs = d.querySelectorAll('img,image'); } catch (e) { imgs = null; }
        var pending = 0;
        var i;
        for (i = 0; imgs && i < imgs.length; i++) {
          if (!imgs[i].complete) pending++;
        }
        if (pending === 0) {
          doubleRaf(d).then(function () { finish('ready'); });
          return;
        }
        var left = pending;
        function onSettled() {
          left--;
          if (left <= 0) doubleRaf(d).then(function () { finish('ready'); });
        }
        for (i = 0; imgs && i < imgs.length; i++) {
          if (imgs[i].complete) continue;
          try {
            imgs[i].addEventListener('load', onSettled, { once: true });
            imgs[i].addEventListener('error', onSettled, { once: true });
          } catch (e) {
            left--; // 不支持事件的老内核：当作已就绪，别把门卡死
          }
        }
        if (left <= 0) doubleRaf(d).then(function () { finish('ready'); });
      }
      function afterFonts() { waitImages(); }
      if (d.fonts && d.fonts.ready) d.fonts.ready.then(afterFonts, afterFonts);
      else afterFonts();
    });
  }

  function varsCss() {
    return ':root{' +
      '--reader-surface:' + cfg.surfaceColor + ';' +
      '--reader-text:' + cfg.textColor + ';' +
      '--reader-safe-width:' + cfg.safeWidth + 'px;' +
      '--reader-safe-height:' + cfg.safeHeight + 'px;' +
      '--reader-pad-top:' + cfg.padTop + 'px;' +
      '--reader-pad-left:' + cfg.padLeft + 'px;' +
      '--reader-column-gap:' + cfg.columnGap + 'px;' +
      '--reader-zoom:' + cfg.zoom + ';' +
      '--reader-font-size:' + cfg.fontSize + 'px;' +
      '--reader-line-height:' + cfg.lineHeight + ';' +
      '--reader-para-spacing:' + cfg.paragraphSpacing + 'em;' +
      '--reader-text-indent:' + cfg.textIndent + 'em;' +
      '--reader-text-align:' + cfg.textAlign + ';' +
      '--reader-font-family:' + cfg.fontFamily + ';' +
      '}';
  }

  function merge(o) {
    if (!o) return;
    for (var k in o) {
      if (Object.prototype.hasOwnProperty.call(o, k)) cfg[k] = o[k];
    }
  }

  // 当前视口命中的锚点（目录高亮 / 书签摘要依赖它）。
  // 只认 setAnchors 下发的 id 列表，避免扫描整本文档。
  function collectVisibleIds(d) {
    var out = [];
    if (!d || !currentAnchors || !currentAnchors.length) return out;
    var w = childWin();
    var innerW = w ? w.innerWidth : 0;
    var innerH = w ? w.innerHeight : 0;
    for (var i = 0; i < currentAnchors.length; i++) {
      var el = null;
      try { el = d.getElementById(currentAnchors[i]); } catch (e) { el = null; }
      if (!el || !el.getBoundingClientRect) continue;
      var r = el.getBoundingClientRect();
      if (r.width === 0 && r.height === 0) continue;
      if (r.right > 0 && r.left < innerW && r.bottom > 0 && r.top < innerH) {
        out.push(currentAnchors[i]);
      }
    }
    return out;
  }
  function reportAnchors() {
    try {
      FlutterBridge.onScrollAnchors(collectVisibleIds(childDoc()));
    } catch (e) {}
  }

  // 注入一段后重新注入样式，并报一次页数（loadFrame / updateTheme 共用）
  function pumpSlot(slot) {
    var d = docOf(slot);
    if (!d) return;
    injectCss(d, 'reader-frame-base', cssText || parentBaseCss());
    injectCss(d, 'reader-frame-vars', varsCss());
  }
  function pump() { pumpSlot('curr'); }

  function loadIntoSlot(slot, url, timeoutMs) {
    var limit = timeoutMs || 6000;
    return new Promise(function (resolve, reject) {
      var f = frameOf(slot);
      if (!f) { reject(new Error('no #frame-' + slot)); return; }
      if (!genBySlot[slot]) genBySlot[slot] = 0;
      var myGen = ++genBySlot[slot];
      var settled = false;
      var timer = setTimeout(function () {
        if (settled) return;
        settled = true;
        reject(new Error('iframe onload 超时 ' + limit + 'ms: ' + url));
      }, limit);

      f.onload = function () {
        if (myGen !== genBySlot[slot] || settled) return;
        settled = true;
        clearTimeout(timer);
        var done = false;
        function go() { if (done) return; done = true; resolve(myGen); }
        try { requestAnimationFrame(function () { requestAnimationFrame(go); }); } catch (e) {}
        setTimeout(go, 120);
      };
      f.src = url;
    });
  }
  function loadFrameInto(url) { return loadIntoSlot('curr', url); }

  window.FlutterBridge = window.FlutterBridge || {
    onEventFinished: function (token) {
      if (window.flutter_inappwebview) window.flutter_inappwebview.callHandler('onEventFinished', token);
    },
    onPageCountReady: function (total) {
      if (window.flutter_inappwebview) window.flutter_inappwebview.callHandler('onPageCountReady', total);
    },
    onPageChanged: function (page) {
      if (window.flutter_inappwebview) window.flutter_inappwebview.callHandler('onPageChanged', page);
    },
    onScrollAnchors: function (ids) {
      if (window.flutter_inappwebview) window.flutter_inappwebview.callHandler('onScrollAnchors', ids);
    }
  };

  // ── Stage 2B：父页命中判定（操作对象是 iframe 子文档） ──────────────
  // 与旧 reader_script.dart 的差别：旧版在章节文档内执行、直接用 document；
  // 新版只在父页执行，所有查询走 childDoc()。iframe 是 inset:0 铺满的，
  // 所以 Flutter 传进来的局部坐标与子文档视口坐标 1:1，无需再换算滚动偏移。
  var HIT_TOLERANCE = 20;

  function dAttr(el, name) {
    return (el && el.getAttribute) ? el.getAttribute(name) : null;
  }
  function dHasClass(el, name) {
    if (!el) return false;
    var want = String(name).toLowerCase();
    if (el.classList && typeof el.classList.contains === 'function') {
      return el.classList.contains(name);
    }
    var raw = String(el.className || '').toLowerCase();
    return (' ' + raw + ' ').indexOf(' ' + want + ' ') !== -1;
  }
  function dClosest(el, tag) {
    var want = String(tag).toLowerCase();
    var node = el;
    while (node && node.nodeType === 1) {
      if (String(node.tagName || '').toLowerCase() === want) return node;
      node = node.parentElement;
    }
    return null;
  }
  function rectOf(el) {
    if (!el || !el.getBoundingClientRect) return null;
    var r = el.getBoundingClientRect();
    return { left: r.left, top: r.top, width: r.width, height: r.height };
  }
  function rectDistance(r, x, y) {
    if (!r) return 1e9;
    var dx = 0;
    var dy = 0;
    if (x < r.left) dx = r.left - x;
    else if (x > r.left + r.width) dx = x - (r.left + r.width);
    if (y < r.top) dy = r.top - y;
    else if (y > r.top + r.height) dy = y - (r.top + r.height);
    return Math.sqrt(dx * dx + dy * dy);
  }
  function collapseText(s) {
    return String(s || '').replace(/\s+/g, ' ').trim();
  }
  function hrefId(href) {
    var h = String(href || '');
    var at = h.indexOf('#');
    if (at < 0 || at >= h.length - 1) return '';
    var raw = h.substring(at + 1);
    try { return decodeURIComponent(raw); } catch (e) { return raw; }
  }

  // 纯函数：把 href 分类。抽出来是为了能在 Node 里直接单测，不依赖 DOM。
  function classifyHref(rawHref) {
    var h = String(rawHref || '');
    if (!h) return 'none';
    if (h.charAt(0) === '#') return 'anchor';
    if (/^https?:/i.test(h) || /^mailto:/i.test(h) || /^tel:/i.test(h)) {
      return 'external';
    }
    return 'internal';
  }

  // 脚注内容提取，形态对齐旧实现（顺序即优先级）：
  //   ① img[zy-footnote] / img.duokan-footnote  → 属性文本
  //   ② 多看 <note> 内 <aside> 按序号配对
  //   ③ 仅 title 且 href 为空/"#"
  //   ④ EPUB3 epub:type="noteref"（或 duokan 的 # 链接）→ 按 id 去本文档找
  function footnoteHtmlFor(d, el) {
    var img = dClosest(el, 'img');
    if (img) {
      // 只有带 zy-footnote 的图片才是脚注；普通图片的 alt 是替代文本，
      // 不能当脚注（否则图片页会把翻页点击吃成"脚注"）。
      var zy = dAttr(img, 'zy-footnote');
      if (zy) return '<div>' + zy + '</div>';
      if (dHasClass(img, 'duokan-footnote')) {
        var it = dAttr(img, 'alt') || dAttr(img, 'title') || '';
        if (it) return '<div>' + it + '</div>';
      }
    }
    var a = dClosest(el, 'a');
    if (!a) return '';
    var rawHref = dAttr(a, 'href') || '';
    var epubType = dAttr(a, 'epub:type') || dAttr(a, 'data-epub-type') || '';
    epubType = String(epubType).toLowerCase();
    if (!epubType && String(dAttr(a, 'role') || '').toLowerCase() === 'doc-noteref') {
      epubType = 'noteref';
    }
    var title = dAttr(a, 'title');

    if (dHasClass(a, 'duokan-footnote')) {
      var note = dClosest(a, 'note');
      if (note && note.querySelectorAll) {
        var asides = note.querySelectorAll('aside');
        var siblings = note.querySelectorAll('a');
        var index = -1;
        for (var i = 0; i < siblings.length; i++) {
          if (siblings[i] === a) index = i;
        }
        if (asides.length && index >= 0 && index < asides.length) {
          var aside = asides[index];
          return aside.outerHTML || collapseText(aside.textContent);
        }
      }
    }
    if (title && (!rawHref || rawHref === '#')) {
      return '<div class="footnote-content">' + title + '</div>';
    }
    if (epubType === 'noteref' ||
        (dHasClass(a, 'duokan-footnote') && rawHref.charAt(0) === '#')) {
      var id = hrefId(rawHref);
      if (id) {
        var target = d.getElementById(id);
        // 跨文件引用（如 ch3 → ch1#fn1）在当前文档里查不到 id，会返回空，
        // 由上层按普通书内链接处理：跳章 + 定位到脚注，不弹窗。这是已知行为差异。
        if (target) return target.outerHTML || collapseText(target.textContent);
      }
    }
    return '';
  }

  // 20px 容错：先看点击点附近有没有脚注标记，命中就吃掉这次点击。
  function findFootnote(d, x, y) {
    if (!d || !d.querySelectorAll) return null;
    // 注意：XHTML 里 epub:type 是**命名空间属性**，用 CSS 属性选择器匹配它
    // 在 XML 文档中恒为 0（实测连前缀属性本身也取不到），只能退回 getAttribute 判定。
    // 候选集限定为 a/img/span.notes 等少量元素，避免对整章做全量扫描。
    var list = null;
    try {
      list = d.querySelectorAll(
        'a, img, span.notes, .notes, [role="doc-noteref"], [zy-footnote], [title]'
      );
    } catch (e) {
      return null;
    }
    var best = null;
    var bestDistance = 1e9;
    for (var i = 0; i < list.length; i++) {
      var el = list[i];
      var r = rectOf(el);
      if (!r || r.width <= 0 || r.height <= 0) continue;
      var distance = rectDistance(r, x, y);
      if (distance > HIT_TOLERANCE || distance >= bestDistance) continue;
      var html = footnoteHtmlFor(d, el);
      if (!html) continue;
      best = { html: html, rect: r };
      bestDistance = distance;
    }
    return best;
  }

  function checkTapElementAtD(x, y) {
    var d = childDoc();
    if (!d || !d.elementFromPoint) return { kind: 'none' };
    if (!isFinite(x) || !isFinite(y)) return { kind: 'none' };

    var footnote = findFootnote(d, x, y);
    if (footnote) {
      return { kind: 'footnote', html: footnote.html, rect: footnote.rect };
    }

    var el = null;
    try { el = d.elementFromPoint(x, y); } catch (e) { el = null; }
    if (el && el.nodeType === 3) el = el.parentElement;
    if (!el) return { kind: 'none' };

    var anchor = dClosest(el, 'a');
    if (anchor) {
      var rawHref = dAttr(anchor, 'href') || '';
      var kind = classifyHref(rawHref);
      if (kind === 'anchor') {
        return { kind: 'anchor', href: rawHref, rawHref: rawHref, rect: rectOf(anchor) };
      }
      if (kind === 'none') return { kind: 'none', rect: rectOf(anchor) };
      return {
        kind: 'link',
        href: anchor.href || rawHref,
        rawHref: rawHref,
        rect: rectOf(anchor)
      };
    }

    var img = dClosest(el, 'img');
    if (img) {
      return { kind: 'image', src: img.src || dAttr(img, 'src') || '', rect: rectOf(img) };
    }
    return { kind: 'none' };
  }

  // ── Stage 3：三帧轮播 ────────────────────────────────────────────
  // 预热：prev 停末页、next 停首页、curr 停首页。加载三帧是并行的，
  // 收敛点在 Promise.all —— 任何一帧 onload 超时都会走 reject，交给 Dart 降级。
  function setScroll(slot, page) {
    var body = bodyOf(docOf(slot));
    if (!body) return;
    body.scrollLeft = dirSign(docOf(slot)) * page * step();
  }

  // Stage 4A-⑥：三帧一致。记录每帧"装载完成时"的页数，轮播后比对；
  // 不一致说明资源迟到或样式被覆盖，用 console.warn 暴露给 Dart 日志。
  var slotPagesByUrl = {};
  function normalizeUrl(u) {
    var t = String(u || '');
    var at = t.indexOf('#');
    return at >= 0 ? t.substring(0, at) : t;
  }
  function rememberPages(url, slot) {
    if (!url) return;
    slotPagesByUrl[normalizeUrl(url)] = pageCount(slot);
  }

  function startCarousel(prevUrl, currUrl, nextUrl) {
    // 逐帧预热：每帧 onload 后立刻 pump 并定位。
    // 关键：prev/next 失败只丢预热（捕获后吞掉），**只有 curr 失败才致命**；
    // 三帧并行的 Promise.all 一旦被某个长章超时拖垮，会连 curr 的 CSS 都不注入
    // （2026-12-06 实测：curr 变成 colW=auto、页数从 166 掉到 7）。
    function warm(slot, url, tail) {
      if (!url) return Promise.resolve();
      return loadIntoSlot(slot, url, 12000).then(function () {
        pumpSlot(slot);
        // 预热槽也要等资源：prev 的"末页"依赖正确的 totalPages。
        return resourceGate(slot).then(function () {
          rememberPages(url, slot);
          if (tail === 'last') setScroll(slot, pageCount(slot) - 1);
          else setScroll(slot, 0);
        });
      }, function () {});
    }

    var curr = loadIntoSlot('curr', currUrl, 12000).then(function () {
      pumpSlot('curr');
      setScroll('curr', 0);
      return resourceGate('curr').then(function () {
        rememberPages(currUrl, 'curr');
      });
    });

    return Promise.all([
      curr,
      warm('prev', prevUrl, 'last'),
      warm('next', nextUrl, 'first')
    ]);
  }

  // 只改 id：CSS 的 z-index/opacity 按 id 生效，内容不搬家（铁律 5）。
  // 返回 false 表示四个槽不齐（骨架没按三帧渲染）。
  function rotateFrames(dir) {
    var p = frameOf('prev');
    var c = frameOf('curr');
    var n = frameOf('next');
    var t = frameOf('temp');
    if (!p || !c || !n || !t) return false;
    if (dir > 0) {
      p.id = 'frame-temp';
      c.id = 'frame-prev';
      n.id = 'frame-curr';
      t.id = 'frame-next';
    } else {
      n.id = 'frame-temp';
      c.id = 'frame-next';
      p.id = 'frame-curr';
      t.id = 'frame-prev';
    }
    var cur = docOf('curr');
    if (cur) {
      var key = normalizeUrl(cur.URL);
      var expected = slotPagesByUrl[key];
      var actual = pageCount('curr');
      if (typeof expected === 'number' && expected !== actual) {
        try {
          console.warn(
            '[frame] 三帧页数不一致 url=' + key +
            ' expected=' + expected + ' actual=' + actual
          );
        } catch (e) {}
      }
    }
    return true;
  }

  function framesInfo() {
    var slots = ['prev', 'curr', 'next', 'temp'];
    var out = [];
    for (var i = 0; i < slots.length; i++) {
      var el = frameOf(slots[i]);
      if (!el) continue;
      var z = '';
      var op = '';
      try {
        var cs = window.getComputedStyle(el);
        z = cs.zIndex;
        op = cs.opacity;
      } catch (e) {}
      var d = docOf(slots[i]);
      out.push({
        slot: slots[i],
        id: el.id,
        url: (d && d.URL) ? d.URL : '',
        pageCount: d ? pageCount(slots[i]) : 0,
        page: d ? pageIndex(slots[i]) : 0,
        z: z,
        opacity: op
      });
    }
    return out;
  }

  window.frameApi = {
    // 存配置与 CSS，不碰 DOM（此时 iframe 可能还没加载）。
    // 返回 JSON 探针串（不使用数字：Android evaluateJavascript 对纯数字可能回 null）。
    // 探针字段用于区分 S2-01 的四种失败含义：
    //   hasApi=false → 脚本没执行/报错；
    //   cfgOk=false  → cfgJson 解析失败（err 带原因）；
    //   cssLen=0     → 传参为空且父页内联副本也取不到；
    //   ok=true 但 Dart 收到 null → 平台返回值解析问题。
    init: function (cfgJson, css) {
      var r = { ok: false, hasApi: false, argsLen: 0, cssType: '', cssLen: 0, cfgOk: false, err: '' };
      try {
        r.hasApi = !!window.frameApi;
        r.cssType = typeof css;
        if (css && String(css).length) cssText = String(css);
        else if (!cssText) cssText = parentBaseCss();
        r.cssLen = cssText ? cssText.length : 0;
        r.argsLen = (cfgJson ? String(cfgJson).length : 0) + r.cssLen;
        merge(JSON.parse(cfgJson));
        r.cfgOk = true;
        r.ok = true;
      } catch (e) {
        r.err = (e && e.message) ? String(e.message) : String(e);
      }
      return JSON.stringify(r);
    },

    // 加载章节：src 导航 → onload → 注入 CSS/变量 → 等字体 → 双 rAF → 报页数
    loadFrame: function (token, url) {
      loadFrameInto(url).then(function () {
        pump();
        return resourceGate('curr');
      }).then(function () {
        rememberPages(url, 'curr');
        FlutterBridge.onPageCountReady(pageCount());
        FlutterBridge.onPageChanged(pageIndex());
        reportAnchors();
        FlutterBridge.onEventFinished(token);
      }, function (err) {
        FlutterBridge.onPageCountReady(1);
        FlutterBridge.onPageChanged(0);
        FlutterBridge.onEventFinished(token);
      });
    },

    goToPage: function (token, page) {
      var d = childDoc();
      var body = bodyOf(d);
      if (!body) { FlutterBridge.onEventFinished(token); return; }
      var count = pageCount();
      var target = Math.max(0, Math.min(page, count - 1));
      if (degradedMode) {
        var root = scrollRoot(d);
        if (root) root.scrollTop = target * step();
      } else {
        body.scrollLeft = dirSign(d) * target * step();
      }
      doubleRaf(d).then(function () {
        FlutterBridge.onPageChanged(pageIndex());
        reportAnchors();
        FlutterBridge.onEventFinished(token);
      });
    },

    updateTheme: function (token, themeJson) {
      merge(JSON.parse(themeJson));
      pump();
      doubleRaf(childDoc()).then(function () {
        FlutterBridge.onPageCountReady(pageCount());
        FlutterBridge.onPageChanged(pageIndex());
        FlutterBridge.onEventFinished(token);
      });
    },

    setAnchors: function (anchors) {
      currentAnchors = anchors || [];
    },

    restoreScrollRatio: function (token, ratio) {
      var r = Math.max(0, Math.min(1, ratio));
      window.frameApi.goToPage(token, Math.round(r * pageCount()));
    },

    scrollToAnchor: function (token, anchor) {
      if (!anchor || anchor === 'top') { window.frameApi.goToPage(token, 0); return; }
      var d = childDoc();
      var el = null;
      try { el = d.getElementById(anchor); } catch (e) { el = null; }
      if (!el) { window.frameApi.goToPage(token, 0); return; }
      try { el.scrollIntoView(); } catch (e) {}
      FlutterBridge.onPageChanged(pageIndex());
      reportAnchors();
      FlutterBridge.onEventFinished(token);
    },

    // ── Stage 3：三帧 ─────────────────────────────────────────────
    // 下发 prev/curr/next 三个 URL，并行加载并各自预热；收敛后按 curr 上报。
    loadCarousel: function (token, prevUrl, currUrl, nextUrl) {
      startCarousel(prevUrl || '', currUrl || '', nextUrl || '').then(function () {
        FlutterBridge.onPageCountReady(pageCount());
        FlutterBridge.onPageChanged(pageIndex());
        reportAnchors();
        FlutterBridge.onEventFinished(token);
      }, function (err) {
        FlutterBridge.onPageCountReady(1);
        FlutterBridge.onPageChanged(0);
        FlutterBridge.onEventFinished(token);
      });
    },

    // 轮播一步：dir>0 前进。新的 next 槽内容由 Dart 侧补载（这里只负责切换）。
    cycleFrames: function (token, dir) {
      var ok = rotateFrames(Number(dir) >= 0 ? 1 : -1);
      doubleRaf(docOf('curr')).then(function () {
        FlutterBridge.onPageCountReady(pageCount());
        FlutterBridge.onPageChanged(pageIndex());
        reportAnchors();
        FlutterBridge.onEventFinished(token);
      });
      return ok ? 'ok' : 'no-slots';
    },

    // 等待可渲染（Stage 3-E）：字体就绪 + 图片 complete + 双 rAF。
    // 图片不阻塞到底：最多再等 300ms 就放行，避免一张大图拖死首屏。
    waitForRender: function (token) {
      var d = childDoc();
      var done = false;
      function finish() {
        if (done) return;
        done = true;
        FlutterBridge.onEventFinished(token);
      }
      var hardTimer = setTimeout(finish, 600);
      var waited = 0;
      function checkImages() {
        var imgs = null;
        try { imgs = d ? d.querySelectorAll('img,image') : null; } catch (e) { imgs = null; }
        var pending = 0;
        var w = winOf('curr');
        var innerW = w ? w.innerWidth : 0;
        var innerH = w ? w.innerHeight : 0;
        for (var i = 0; imgs && i < imgs.length; i++) {
          if (imgs[i].complete) continue;
          // 只等**视口内**的图片：整章 10 张图全等，首屏至少多花 200ms。
          var r = null;
          try { r = imgs[i].getBoundingClientRect(); } catch (e) { r = null; }
          if (!r) continue;
          if (r.right > 0 && r.left < innerW && r.bottom > 0 && r.top < innerH) pending++;
        }
        if (pending > 0 && waited < 100) {
          waited += 50;
          setTimeout(checkImages, 50);
          return;
        }
        clearTimeout(hardTimer);
        doubleRaf(d).then(finish);
      }
      function afterFonts() { checkImages(); }
      if (d && d.fonts && d.fonts.ready) d.fonts.ready.then(afterFonts, afterFonts);
      else afterFonts();
    },

    // 进入/退出降级态（Stage 4B-④）。真正的「能不能滚」由 body 行内样式决定。
    setDegraded: function (token, flag) {
      applyDegraded(!!flag);
      var d = childDoc();
      doubleRaf(d).then(function () {
        FlutterBridge.onPageCountReady(pageCount());
        FlutterBridge.onPageChanged(pageIndex());
        FlutterBridge.onEventFinished(token);
      });
    },

    // 降级态下的滚动手势（像素位移），普通分页态忽略。
    scrollBy: function (token, dy) {
      var d = childDoc();
      var root = scrollRoot(d);
      if (degradedMode && root) {
        root.scrollTop = (root.scrollTop || 0) + Number(dy || 0);
      }
      doubleRaf(d).then(function () {
        FlutterBridge.onPageChanged(pageIndex());
        FlutterBridge.onEventFinished(token);
      });
    },

    // 单槽补载：轮播切走后用它把新的 next 填上（只加载，不动其它槽）
    // 内存压力：把非当前帧置空，真正释放文档与解码后的图片。
    // 只动 prev/next/temp，curr 必须保留，否则用户当前页会白屏。
    releaseIdle: function () {
      var released = 0;
      ['prev', 'next', 'temp'].forEach(function (slot) {
        var f = frameOf(slot);
        if (!f) return;
        try {
          f.removeAttribute('src');
          f.src = 'about:blank';
          released++;
        } catch (e) {}
      });
      return String(released);
    },

    loadSlot: function (token, slot, url) {
      loadIntoSlot(slot, url, 12000).then(function () {
        pumpSlot(slot);
        setScroll(slot, 0);
        rememberPages(url, slot);
        FlutterBridge.onEventFinished(token);
      }, function () {
        FlutterBridge.onEventFinished(token);
      });
    },

    // 单槽定位：page<0 表示末页。切槽后用来把 prev 拉回末页。
    goSlotToPage: function (token, slot, page) {
      var count = pageCount(slot);
      var want = Number(page);
      var target = want < 0 ? count - 1 : Math.max(0, Math.min(want, count - 1));
      setScroll(slot, target);
      doubleRaf(docOf(slot)).then(function () {
        if (slot === 'curr') FlutterBridge.onPageChanged(pageIndex());
        FlutterBridge.onEventFinished(token);
      });
    },

    // 调试：每帧的 slot/id/url/页数/页码/层级/透明度（三帧校验用）
    debugFrames: function () { return JSON.stringify(framesInfo()); },

    // 命中判定（S2-06）：返回 JSON 串
    // {kind: footnote|link|anchor|image|none, href, html, src, rect}
    checkTapElementAt: function (x, y) {
      try {
        return JSON.stringify(checkTapElementAtD(Number(x), Number(y)));
      } catch (e) {
        return JSON.stringify({ kind: 'none', err: String((e && e.message) || e) });
      }
    },

    // 书签摘要（S2-09）：锚点文本压缩空白；为空则退到下一个兄弟节点，对齐旧层
    excerptAtAnchor: function (anchorId, maxLength) {
      var d = childDoc();
      var id = String(anchorId || '');
      if (!d || !id) return '';
      var el = null;
      try { el = d.getElementById(id); } catch (e) { el = null; }
      if (!el) return '';
      var text = collapseText(el.textContent);
      if (!text && el.nextElementSibling) {
        text = collapseText(el.nextElementSibling.textContent);
      }
      var max = Number(maxLength);
      if (!isFinite(max) || max <= 0) max = 120;
      return text.length <= max ? text : text.substring(0, max) + '…';
    },

    // 单测钩子：href 分类是纯函数，Node 侧可直接调用，不依赖 DOM
    classifyHref: function (h) { return classifyHref(h); },

    // 同步返回几何（不 token），供 Dart 兜底回填页数 + CDP 验收
    debugGeometry: function () {
      var d = childDoc();
      var w = childWin();
      var body = bodyOf(d);
      var safeW = Math.round(cfg.safeWidth);
      var cs = (w && body) ? w.getComputedStyle(body) : null;
      return {
        innerW: w ? w.innerWidth : -1,
        bodyW: body ? Math.round(body.getBoundingClientRect().width) : -1,
        clientW: body ? body.clientWidth : -1,
        colWidth: cs ? Math.round(parseFloat(cs.columnWidth)) : -1,
        safeWidth: safeW,
        scrollWidth: body ? body.scrollWidth : 0,
        scrollTop: (function () {
          var r = scrollRoot(d);
          return r ? Math.round(r.scrollTop || 0) : 0;
        })(),
        scrollHeight: (function () {
          var r = scrollRoot(d);
          return r ? r.scrollHeight : 0;
        })(),
        degraded: degradedMode,
        pageCount: pageCount(),
        touchAction: cs ? cs.touchAction : 'n/a',
        overscroll: cs ? cs.overscrollBehavior : 'n/a'
      };
    }
  };
})();
''';
