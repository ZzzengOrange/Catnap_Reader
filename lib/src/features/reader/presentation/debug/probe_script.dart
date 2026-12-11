// Stage 2.0 微探针的父页脚本。
//
// 与 `lib/src/web/reader_script.dart` 同样的组织方式：一个 Dart 原始字符串常量
// （`kProbeJs`），由 `tool/verify_probe_js.mjs` 从源码里切出来做语法与结构校验
// （不需要 flutter test）。
//
// 设计前提（Stage 2.0 计划）：
// - iframe 是 `sandbox="allow-same-origin"`（**无** allow-scripts），所以章节脚本不执行，
//   所有逻辑必须在这里的父页跑；
// - `.xhtml` 以 `application/xhtml+xml` 返回 → 子文档是 XML：`document.body/head` 可能为 null，
//   `innerHTML` 不可靠，`documentElement.style` 不存在，`createElement` 可能落到 null 命名空间；
// - 因此这里所有 DOM 访问都有 XML 兜底路径，并且**只用字符量**判断样式是否生效。

const String kProbeJs = r'''
(function () {
  'use strict';

  var NS = 'http://www.w3.org/1999/xhtml';
  var TIMEOUT_MS = 6000;
  var P = window.__probe = window.__probe || {};

  P.state = 'idle';
  P.runs = [];
  P.result = null;
  P.gate = null;
  P.done = false;
  P.gen = 0;
  P.hits = P.hits || { normal: 0, custom: 0 };
  P.bootstrap = {
    url: document.URL,
    hasFrame: !!document.getElementById('f'),
    crossDocAtStart: false
  };
  try {
    P.bootstrap.crossDocAtStart = !!document.getElementById('f').contentDocument;
  } catch (e) {
    P.bootstrap.crossDocAtStart = 'throw:' + e;
  }

  function now() {
    return (window.performance && performance.now) ? performance.now() : Date.now();
  }

  function frame() { return document.getElementById('f'); }

  function childDoc() {
    try { return frame().contentDocument; } catch (e) { return null; }
  }

  function childWin() {
    try { return frame().contentWindow; } catch (e) { return null; }
  }

  // XML 文档里 document.body / document.head 可能为 null，统一走 getElementsByTagName
  function firstTag(d, tag) {
    if (!d || !d.getElementsByTagName) return null;
    var list = d.getElementsByTagName(tag);
    return (list && list.length) ? list[0] : null;
  }

  function bodyOf(d) { return d ? (d.body || firstTag(d, 'body')) : null; }
  function rootOf(d) { return d ? d.documentElement : null; }

  // createElement('style') 在 XML 文档里可能落到 null 命名空间 → 优先 createElementNS
  function makeStyle(d) {
    var el = null;
    try { if (d.createElementNS) el = d.createElementNS(NS, 'style'); } catch (e) {}
    if (!el) { try { el = d.createElement('style'); } catch (e2) {} }
    return el;
  }

  // 不用 getElementById 判重：XML 文档下 id 类型依赖 DTD 声明，可能永远返回 null
  function findStyle(d, id) {
    var list = (d && d.getElementsByTagName) ? d.getElementsByTagName('style') : null;
    for (var i = 0; list && i < list.length; i++) {
      if (list[i].getAttribute && list[i].getAttribute('id') === id) return list[i];
    }
    return null;
  }

  function ensureStyle(d, id, text) {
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
    return el;
  }

  // XML 下 innerHTML 行为不保证；正文长度改用 textContent 去空白
  function textLenOf(body) {
    if (!body) return -1;
    var t = (typeof body.textContent === 'string') ? body.textContent : '';
    return String(t).replace(/\s+/g, '').length;
  }

  function frameBox() {
    var f = frame();
    if (!f || !f.getBoundingClientRect) return { w: 0, h: 0 };
    var r = f.getBoundingClientRect();
    return { w: Math.round(r.width), h: Math.round(r.height) };
  }

  // ── ① 加载：src 导航 + generation 守卫（⑥ 重载的前提） ──────────────
  function loadFrame(url) {
    return new Promise(function (resolve, reject) {
      var f = frame();
      if (!f) { reject(new Error('骨架里没有 #f')); return; }

      var gen = ++P.gen;
      var settled = false;
      var timer = setTimeout(function () {
        if (settled) return;
        settled = true;
        reject(new Error('iframe onload 超时 ' + TIMEOUT_MS + 'ms: ' + url));
      }, TIMEOUT_MS);

      f.onload = function () {
        // 过期的 onload 一律丢弃：第二次 src 之后旧回调可能还在队列里
        if (gen !== P.gen || settled) return;
        settled = true;
        clearTimeout(timer);

        var fired = false;
        function go() {
          if (fired) return;
          fired = true;
          resolve(gen);
        }
        // 双 rAF 等一帧排版，再用 120ms 兜底（与 reader_script 的 afterPaint 同策略）
        try {
          requestAnimationFrame(function () {
            requestAnimationFrame(go);
          });
        } catch (e) {}
        setTimeout(go, 120);
      };

      P.state = 'loading';
      f.src = url;
    });
  }

  // ── ② 样式注入：生产 CSS + CSS 变量 + 一条可读回的探针规则 ──────────
  function injectStyle(d, cfg, cssText) {
    var out = {
      method: 'none',
      appendedTo: 'none',
      elementStyleAvailable: false,
      computedOutline: '',
      varApplied: false,
      styleCount: -1
    };
    var root = rootOf(d);
    var body = bodyOf(d);
    if (!d || !root) return out;

    var head = firstTag(d, 'head');
    out.appendedTo = head ? 'head' : 'documentElement';

    // A. 生产同款 CSS（由 Dart 传 kReaderAllCss 进来，便于 Stage 2 换成 reader_frame_css）
    var base = ensureStyle(d, 'reader-probe-base', cssText);
    if (base) {
      out.method = (base.namespaceURI && base.namespaceURI !== '') ? 'style-tag-ns' : 'style-tag';
    }

    // B. CSS 变量：必须写进 :root{} 规则（XML 下 documentElement.style 可能不存在）
    ensureStyle(d, 'reader-probe-vars',
      ':root{' +
      '--reader-surface:' + cfg.surfaceColor + ';' +
      '--reader-text:' + cfg.textColor + ';' +
      '--reader-safe-width:' + cfg.safeWidth + 'px;' +
      '--reader-safe-height:' + cfg.safeHeight + 'px;' +
      '--reader-pad-top:0px;' +
      '--reader-pad-left:0px;' +
      '--reader-zoom:' + cfg.zoom + ';' +
      '--reader-font-size:' + cfg.fontSize + 'px;' +
      '--reader-column-gap:' + cfg.columnGap + 'px;' +
      '}');

    try {
      out.elementStyleAvailable = !!(root.style && root.style.setProperty);
    } catch (e) {
      out.elementStyleAvailable = false;
    }

    // C. 生效判据：写一条 body{outline:Npx} 再读计算值。
    //    "style 元素插进去了" ≠ "样式生效了"，只能看计算值。
    ensureStyle(d, 'reader-probe-rule',
      'body{outline:' + cfg.probeOutline + ' solid rgba(0,0,0,0) !important}');

    var w = childWin();
    try {
      out.computedOutline = w.getComputedStyle(body).outlineWidth;
      out.varApplied = (out.computedOutline === cfg.probeOutline);
    } catch (e) {
      out.computedOutline = 'throw:' + e;
      out.varApplied = false;
    }

    var styles = d.getElementsByTagName('style');
    out.styleCount = styles ? styles.length : -1;
    return out;
  }

  // ── ③ 父页对子文档的监听是否可达 ────────────────────────────────
  function eventProbe(d) {
    if (!d) return { pass: false, error: 'no doc' };
    var got = false;
    var err = null;
    function handler() { got = true; }
    try {
      d.addEventListener('catnap-probe', handler, false);
      var ev = d.createEvent ? d.createEvent('Event') : null;
      if (!ev) {
        err = 'no createEvent';
      } else {
        ev.initEvent('catnap-probe', false, false);
        // 必须派发在 d 自身：bubbles=false 时派发到 body 不会传到 document，
        // 那样测的是"冒泡"而不是"父页能否给子文档挂监听"。
        d.dispatchEvent(ev);
      }
    } catch (e) {
      err = String(e);
    }
    try { d.removeEventListener('catnap-probe', handler, false); } catch (e2) {}
    return { pass: got, error: err };
  }

  // ── ④ 写 scrollLeft 并读回（scrolling="no" 到底锁不锁，由这里回答） ──
  //
  // 单页章（封面页/标题页）本来就没有可滚距离，判 fail 是测量错误：
  // 这里返回 scrollable=false，由 Dart 侧判 SKIP，并把"滚动能力"交给多页章作证。
  // 不用 padding 撑宽——kReaderPaginationCss 有 box-sizing:border-box，
  // padding 会被吃进宽度里，撑不出可滚范围（踩过一次）。
  function scrollProbe(d, safeWidth) {
    var body = bodyOf(d);
    if (!body) {
      return { pass: false, before: -1, after: -1, target: -1,
               scrollable: false, maxScroll: -1 };
    }
    var maxScroll = body.scrollWidth - body.clientWidth;
    var target = Math.round(safeWidth);
    var before = body.scrollLeft;

    if (maxScroll <= 0) {
      return { pass: false, before: before, after: before, target: target,
               scrollable: false, maxScroll: maxScroll };
    }

    body.scrollLeft = target;
    var after = body.scrollLeft;
    var pass = Math.abs(after - target) <= 2 && after !== before;
    body.scrollLeft = 0;
    return { pass: pass, before: before, after: after, target: target,
             scrollable: true, maxScroll: maxScroll };
  }

  // ── ⑤ 几何等式（与 renderer_math.dart 同式） ─────────────────────
  function geometry(d, cfg) {
    var w = childWin();
    var body = bodyOf(d);
    var safeW = Math.round(cfg.safeWidth);
    var gap = Math.round(cfg.columnGap);
    var tol = 2;

    var innerW = w ? w.innerWidth : -1;
    var rect = (body && body.getBoundingClientRect) ? body.getBoundingClientRect() : null;
    var bodyW = rect ? Math.round(rect.width) : -1;
    var clientW = body ? body.clientWidth : -1;
    var cs = (w && body) ? w.getComputedStyle(body) : null;
    var colWidthRaw = cs ? cs.columnWidth : 'n/a';
    var colWidth = Math.round(parseFloat(colWidthRaw));
    if (isNaN(colWidth)) colWidth = -1;

    var scrollWidth = body ? body.scrollWidth : 0;
    var step = safeW + gap;
    var pageCount = step > 0 ? Math.round((scrollWidth + gap) / step) : 0;

    var eq = Math.abs(innerW - bodyW) <= tol &&
             Math.abs(bodyW - clientW) <= tol &&
             Math.abs(clientW - colWidth) <= tol &&
             Math.abs(colWidth - safeW) <= tol;
    var span = pageCount >= 1 &&
               Math.abs(scrollWidth - (pageCount * step - gap)) <= tol;

    return {
      innerW: innerW,
      bodyW: bodyW,
      clientW: clientW,
      colWidth: colWidth,
      colWidthRaw: colWidthRaw,
      safeWidth: safeW,
      scrollWidth: scrollWidth,
      pageCount: pageCount,
      gap: gap,
      bodyH: rect ? Math.round(rect.height) : -1,
      dpr: w ? w.devicePixelRatio : -1,
      eq: eq,
      span: span,
      pass: eq && span
    };
  }

  function collect(cfg, cssText, seq, url, gen, loadMs) {
    var t0 = now();
    var d = childDoc();
    var w = childWin();
    var body = bodyOf(d);
    var imgs = d ? d.getElementsByTagName('img').length : 0;
    var textLen = textLenOf(body);

    var meta = {
      hasDoc: !!d,
      contentType: (d && d.contentType) ? d.contentType : '',
      ns: (rootOf(d) && rootOf(d).namespaceURI) ? rootOf(d).namespaceURI : '',
      hasHead: !!firstTag(d, 'head'),
      hasBody: !!body,
      textLen: textLen,
      imgCount: imgs,
      styleMethod: 'none',
      appendedTo: 'none',
      elementStyleAvailable: false,
      computedOutline: '',
      styleCount: -1,
      safeWidthSource: cfg.safeWidthSource
    };

    var style = injectStyle(d, cfg, cssText);
    meta.styleMethod = style.method;
    meta.appendedTo = style.appendedTo;
    meta.elementStyleAvailable = style.elementStyleAvailable;
    meta.computedOutline = style.computedOutline;
    meta.styleCount = style.styleCount;

    var ev = eventProbe(d);
    var sc = scrollProbe(d, cfg.safeWidth);
    var geom = geometry(d, cfg);
    geom.before = sc.before;
    geom.after = sc.after;
    geom.scrollable = sc.scrollable;
    geom.maxScroll = sc.maxScroll;

    var checks = {
      // 封面页/图版页没有正文，用 textLen+imgCount 判"有内容"，不能只看文本
      loaded: !!d && (meta.textLen + meta.imgCount) > 0,
      styleInjected: style.varApplied,
      eventDelivery: ev.pass,
      scrollWritable: sc.pass,
      geometry: geom.pass,
      // ⑥ 的三条证据链：没有重复追加 style / generation 真的前进 / 有耗时
      reinject: (seq >= 2) && meta.styleCount === 3 && gen >= 2 && loadMs >= 0
    };

    return {
      seq: seq,
      url: url,
      mimeHint: '',
      checks: checks,
      geom: geom,
      meta: meta,
      event: ev,
      timings: { loadMs: Math.round(loadMs), collectMs: Math.round(now() - t0), gen: gen }
    };
  }

  // Dart 通过 callAsyncJavaScript 调这里，参数由 arguments 注入
  P.run = function (url, cfgJson, cssText, seq, mimeHint) {
    var cfg = (typeof cfgJson === 'string') ? JSON.parse(cfgJson) : cfgJson;
    var box = frameBox();
    cfg.safeWidthSource = (cfg.safeWidth > 0) ? 'dart' : 'measured';
    // safeWidth <= 0 表示"Dart 不预算，由你实测 iframe 盒宽"——
    // 必须实测，外部推算会有几 px 偏差（Stage 0 实测 353 vs 推算 360）
    if (!(cfg.safeWidth > 0)) cfg.safeWidth = box.w;
    if (!(cfg.safeHeight > 0)) cfg.safeHeight = box.h;
    cfg.columnGap = cfg.columnGap || 0;
    cfg.zoom = cfg.zoom || 1;
    cfg.fontSize = cfg.fontSize || 18;

    var t0 = now();
    return loadFrame(url).then(function (gen) {
      var loadMs = now() - t0;
      var result = collect(cfg, cssText, seq, url, gen, loadMs);
      result.mimeHint = mimeHint || '';
      P.result = result;
      P.runs.push(result);
      P.state = 'done';
      return result;
    }, function (err) {
      var fail = {
        seq: seq,
        url: url,
        mimeHint: mimeHint || '',
        error: String((err && err.message) || err),
        checks: { loaded: false, styleInjected: false, eventDelivery: false,
                  scrollWritable: false, geometry: false, reinject: false },
        geom: {},
        meta: {},
        timings: { loadMs: -1, collectMs: -1, gen: P.gen }
      };
      P.result = fail;
      P.runs.push(fail);
      P.state = 'error';
      return fail;
    });
  };

  // 轮询回退用：Dart 侧 callAsyncJavaScript 不可用时读这两个字段
  P.snapshot = function () {
    return { state: P.state, result: P.result, runs: P.runs };
  };
})();
''';
