/// 注入到 WebView 里的阅读器控制器（纯 JS，不引入 TypeScript 工具链）。
const String kReaderControllerJs = r'''
(function () {
  'use strict';

  // 同一份文档只绑一次（防御：万一 HTML 被重复注入控制器）
  if (window.__catnapReaderBound) return;
  window.__catnapReaderBound = true;

  var FlutterBridge = {
    call: function (name) {
      var args = Array.prototype.slice.call(arguments, 1);
      var bridge = window.flutter_inappwebview;
      if (!bridge || !bridge.callHandler) {
        console.warn('[bridge] flutter_inappwebview 还没就绪，丢弃事件：' + name);
        return;
      }
      try {
        // 用 apply 而不是展开语法：旧版 Android WebView 对跨语言边界的
        // spread 有过兼容问题。两种写法在现代内核上等价。
        bridge.callHandler.apply(bridge, [name].concat(args));
      } catch (e) {
        console.warn('[bridge] 发送 ' + name + ' 失败：' + e);
      }
    },

    onViewportResize: function () { this.call('onViewportResize'); },
    onPageCountReady: function (n) { this.call('onPageCountReady', Math.round(n)); },
    onPageChanged: function (i) { this.call('onPageChanged', Math.round(i)); },
    onScrollAnchors: function (a) { this.call('onScrollAnchors', a); },
    onTap: function (x, y) { this.call('onTap', x, y); },
    onLinkTap: function (href, x, y) { this.call('onLinkTap', href, x, y); },
    onFootnoteTap: function (html, l, t, w, h, baseUrl) {
      this.call('onFootnoteTap', html, l, t, w, h, baseUrl);
    },
    onImageLongPress: function (src, x, y, w, h) {
      this.call('onImageLongPress', src, x, y, w, h);
    },
    onSwipe: function (velocity) { this.call('onSwipe', velocity); },
    onEventFinished: function (token) { this.call('onEventFinished', token); },
  };

  function afterPaint(fn) {
    var called = false;
    function finish() {
      if (called) return;
      called = true;
      fn();
    }
    if (typeof window.requestAnimationFrame !== 'function') {
      window.setTimeout(finish, 32);
      return;
    }
    window.requestAnimationFrame(function () {
      window.requestAnimationFrame(finish);
    });
    window.setTimeout(finish, 120);
  }

  function nextFrame(fn) {
    if (typeof window.requestAnimationFrame === 'function') {
      window.requestAnimationFrame(fn);
    } else {
      window.setTimeout(fn, 16);
    }
  }

  // ─────────────────────────────────────────────────────────────
  // ③ 分页配置与状态
  //
  // 所有尺寸由 Dart 下发；这里的默认值只在「第一次 updateTheme 之前」
  // 有意义。JS 不缓存当前页，只缓存配置和锚点。
  // ─────────────────────────────────────────────────────────────
  var config = {
    safeWidth: 300,
    safeHeight: 600,
    columnGap: 0,
    padTop: 0,
    padLeft: 0,
    zoom: 1.0,
    direction: 0, // 0 = 横向翻页；1 = 纵向（预留，本章不启用）
  };

  var activeAnchors = [];
  // 当前章节的「目录锚点」列表（由 Dart 在每次加载章节后下发）。
  // 为空时 reportAnchors 退化为「上报视口内所有 id」。
  var currentAnchors = [];
  var lastReportedPage = -1;

  var LONG_PRESS_MS = 500;
  var LONG_PRESS_MOVE_LIMIT_SQ = 100; // 10px 以内算「没移动」
  var SWIPE_MIN_DISTANCE = 40;
  var SWIPE_MIN_VELOCITY = 200;
  var suppressClickUntil = 0;

  // ─────────────────────────────────────────────────────────────
  // ④ 几何 / DOM 小工具
  // ─────────────────────────────────────────────────────────────
  function closestElement(node, selector) {
    while (node && node.nodeType === 1) {
      if (node.matches && node.matches(selector)) return node;
      node = node.parentElement;
    }
    return null;
  }

  function viewportWidth() {
    return window.innerWidth || document.documentElement.clientWidth || 0;
  }

  function viewportHeight() {
    return window.innerHeight || document.documentElement.clientHeight || 0;
  }

  function makeRect(x, y, width, height) {
    return {
      x: x || 0,
      y: y || 0,
      // 负宽高会让相交判断永远为真/假，直接夹到 0
      width: Math.max(0, width || 0),
      height: Math.max(0, height || 0)
    };
  }

  function rectContains(r, x, y) {
    if (!r) return false;
    return x >= r.x && x <= r.x + r.width && y >= r.y && y <= r.y + r.height;
  }

  function rectIntersects(a, b) {
    if (!a || !b) return false;
    return !(b.x > a.x + a.width ||
             b.x + b.width < a.x ||
             b.y > a.y + a.height ||
             b.y + b.height < a.y);
  }

  function QuadTree(boundary, capacity) {
    this.boundary = boundary;
    this.capacity = Math.max(1, capacity || 4);
    this.items = [];
    this.divided = false;
    this.northwest = null;
    this.northeast = null;
    this.southwest = null;
    this.southeast = null;
  }

  QuadTree.prototype.subdivide = function () {
    var x = this.boundary.x;
    var y = this.boundary.y;
    var w = this.boundary.width / 2;
    var h = this.boundary.height / 2;

    this.northwest = new QuadTree(makeRect(x, y, w, h), this.capacity);
    this.northeast = new QuadTree(makeRect(x + w, y, w, h), this.capacity);
    this.southwest = new QuadTree(makeRect(x, y + h, w, h), this.capacity);
    this.southeast = new QuadTree(makeRect(x + w, y + h, w, h), this.capacity);
    this.divided = true;
  };

  // 跨边界的元素会被同时插入多个子节点（查询时靠调用方按 id 去重，
  // 这里每个 item 是独立的脚注条目，重复命中只是多算几次距离，无副作用）
  QuadTree.prototype.insert = function (item) {
    if (!item || !item.rect) return false;
    if (!rectIntersects(this.boundary, item.rect)) return false;

    if (!this.divided && this.items.length < this.capacity) {
      this.items.push(item);
      return true;
    }

    if (!this.divided) {
      this.subdivide();
      var existing = this.items;
      this.items = [];
      for (var i = 0; i < existing.length; i++) {
        this.insertIntoChildren(existing[i]);
      }
    }
    return this.insertIntoChildren(item);
  };

  QuadTree.prototype.insertIntoChildren = function (item) {
    var inserted = false;
    if (this.northwest.insert(item)) inserted = true;
    if (this.northeast.insert(item)) inserted = true;
    if (this.southwest.insert(item)) inserted = true;
    if (this.southeast.insert(item)) inserted = true;
    return inserted;
  };

  QuadTree.prototype.query = function (range, found) {
    found = found || [];
    if (!range || !rectIntersects(this.boundary, range)) return found;

    for (var i = 0; i < this.items.length; i++) {
      var item = this.items[i];
      if (item.rect && rectIntersects(range, item.rect)) found.push(item);
    }
    if (this.divided) {
      this.northwest.query(range, found);
      this.northeast.query(range, found);
      this.southwest.query(range, found);
      this.southeast.query(range, found);
    }
    return found;
  };

  /// 当前章的脚注索引。null 表示还没建（或这一章没有脚注）。
  var interactionTree = null;

  /// 摊平的条目，只用于调试输出（真机上 debugInteraction 会打印它）。
  var interactionItems = [];

  // ── 元素小工具（都做 feature-detect，假 DOM / 老内核都能跑）──

  function hasClass(el, name) {
    if (!el) return false;
    if (el.classList && typeof el.classList.contains === 'function') {
      return el.classList.contains(name);
    }
    var raw = String(el.className || '').toLowerCase();
    return (' ' + raw + ' ').indexOf(' ' + String(name).toLowerCase() + ' ') !== -1;
  }

  function attr(el, name) {
    if (!el || !el.getAttribute) return null;
    return el.getAttribute(name);
  }

  function hasAttr(el, name) {
    if (!el) return false;
    if (el.hasAttribute) return el.hasAttribute(name);
    return attr(el, name) !== null;
  }

  // 一个元素可能折行成多个矩形：每个都要单独插入，
  // 否则「脚注标记 + 后面一长串文字」会形成一个横跨两行的大命中区。
  function elementRects(el) {
    if (el.getClientRects) {
      var list = el.getClientRects();
      if (list && list.length) return list;
    }
    var one = el.getBoundingClientRect ? el.getBoundingClientRect() : null;
    return one ? [one] : [];
  }

  function textOf(el) {
    if (!el) return '';
    if (typeof el.textContent === 'string') return el.textContent;
    return String(el.innerHTML || '').replace(/<[^>]*>/g, '');
  }

  function outerHtmlOf(el) {
    if (!el) return '';
    if (typeof el.outerHTML === 'string') return el.outerHTML;
    var tag = String(el.tagName || 'div').toLowerCase();
    return '<' + tag + '>' + String(el.innerHTML || '') + '</' + tag + '>';
  }

  // href="#Note%201" → "Note 1"
  function extractTargetIdFromHref(href) {
    if (!href || typeof href !== 'string') return null;
    var hashIndex = href.indexOf('#');
    if (hashIndex < 0 || hashIndex >= href.length - 1) return null;
    var raw = href.substring(hashIndex + 1);
    try {
      return decodeURIComponent(raw);
    } catch (e) {
      return raw;
    }
  }

  function extractFootnoteHtml(targetId) {
    if (!targetId) return '';
    var id = String(targetId).replace(/^#/, '');
    if (!id) return '';

    var el = document.getElementById ? document.getElementById(id) : null;
    if (!el && document.querySelector) {
      try { el = document.querySelector('[name="' + id + '"]'); } catch (e) { el = null; }
    }
    if (!el) return '';

    // 有些书把 id 放在空容器上，内容在下一个兄弟节点
    if (textOf(el).replace(/\s/g, '') === '' && el.nextElementSibling) {
      el = el.nextElementSibling;
    }

    var container = el;
    if (el.closest) {
      container = el.closest('li, aside, section, div, p') || el;
    }

    var tag = String(container.tagName || '').toLowerCase();
    if (tag === 'li' && document.createElement) {
      // 单独一个 <li> 会丢掉编号，包一层 <ol> 补回来
      var ol = document.createElement('ol');
      ol.appendChild(container.cloneNode(true));
      return outerHtmlOf(ol);
    }
    return outerHtmlOf(container);
  }

  /// 扫描当前文档，把六种脚注形态全部插进四叉树。
  ///
  /// 调用时机：每章渲染完成（reportState）、重新分页后（updateTheme）。
  /// **不要每次点击都扫** —— 那是 O(全文档)，一页几百个元素会明显卡。
  function buildInteractionMap() {
    interactionTree = null;
    interactionItems = [];

    var body = document.body;
    if (!body) return;

    var tree = new QuadTree(
      makeRect(0, 0, Math.max(1, body.scrollWidth || 0),
               Math.max(1, body.scrollHeight || 0)),
      4
    );

    var bodyRect = body.getBoundingClientRect
      ? body.getBoundingClientRect()
      : { left: 0, top: 0 };
    var originLeft = bodyRect.left || 0;
    var originTop = bodyRect.top || 0;

    // 视口坐标 → 文档坐标。
    // 文档坐标 = 视口坐标 + 滚动偏移 - body 自身偏移（html 的 padding）。
    // 算错这一步的症状是「第一屏能点，翻到后面就点不中」。
    function toDocRect(rect) {
      if (!rect) return null;
      return makeRect(
        (rect.left || 0) + (body.scrollLeft || 0) - originLeft,
        (rect.top || 0) + (body.scrollTop || 0) - originTop,
        rect.width,
        rect.height
      );
    }

    function add(priority, viewRect, data) {
      if (!viewRect || viewRect.width < 5 || viewRect.height < 5) return;
      if (!data || !String(data).replace(/\s/g, '')) return;
      var item = {
        type: 'footnote',
        priority: priority,
        rect: toDocRect(viewRect),
        data: data
      };
      tree.insert(item);
      interactionItems.push(item);
    }

    // ── 形态 A/B：<img> 上的脚注 ────────────────────────────────
    // 优先级 2：img 形态通常只有一个 alt 文本，内容比 <a> 形态少，
    // 两者重叠时应该让内容更完整的那个赢。
    var images = document.querySelectorAll
      ? document.querySelectorAll('img, image')
      : [];
    for (var i = 0; i < images.length; i++) {
      var img = images[i];
      var isZy = hasAttr(img, 'zy-footnote');
      var isDuokan = !isZy && hasClass(img, 'duokan-footnote');
      if (!isZy && !isDuokan) continue;

      var text = isZy
        ? (attr(img, 'zy-footnote') || '')
        : (attr(img, 'alt') || attr(img, 'title') || '');
      add(2, img.getBoundingClientRect(), '<div>' + text + '</div>');
    }

    // ── 形态 C/D/E + 两种变体：<a> ─────────────────────────────
    // 优先级 3：能拿到完整的 <aside> 结构，内容最多。
    var links = document.querySelectorAll ? document.querySelectorAll('a') : [];
    for (var j = 0; j < links.length; j++) {
      var link = links[j];
      var rawHref = attr(link, 'href');
      var epubType = attr(link, 'epub:type') || attr(link, 'data-epub-type') || '';
      if (!epubType) {
        var role = String(attr(link, 'role') || '').toLowerCase();
        if (role === 'doc-noteref') epubType = 'noteref';
      }
      epubType = String(epubType).toLowerCase();

      var innerHtml = '';
      var matched = false;

      // 变体 1：多看 <note> + <aside> 按「第几个」配对
      if (!rawHref && hasClass(link, 'duokan-footnote')) {
        var noteAncestor = link.closest ? link.closest('note') : null;
        if (noteAncestor && noteAncestor.querySelectorAll) {
          var asides = noteAncestor.querySelectorAll('aside');
          if (asides.length) {
            var allLinks = noteAncestor.querySelectorAll('a');
            var linkIndex = -1;
            for (var k = 0; k < allLinks.length; k++) {
              if (allLinks[k] === link) linkIndex = k;
            }
            if (linkIndex >= 0 && linkIndex < asides.length) {
              innerHtml = outerHtmlOf(asides[linkIndex]);
            } else {
              // 索引对不上：全拼起来，至少让用户看到内容
              for (var m = 0; m < asides.length; m++) {
                innerHtml += outerHtmlOf(asides[m]);
              }
            }
            matched = true;
          }
        }
      }

      // 变体 2：<a class="duokan-footnote"><img alt="..."/></a>
      if (!matched && !rawHref && hasClass(link, 'duokan-footnote')) {
        var childCount = (typeof link.childElementCount === 'number')
          ? link.childElementCount
          : (link.children ? link.children.length : 0);
        if (childCount === 1 && link.children && link.children.length === 1) {
          var child = link.children[0];
          var childTag = String(child.tagName || '').toLowerCase();
          if (childTag === 'img' || childTag === 'image') {
            var alt = attr(child, 'alt') || attr(child, 'title') || '';
            innerHtml = '<div>' + alt + '</div>';
            matched = true;
          }
        }
      }

      // 变体 3：只有 title（href 为空或 "#"）
      if (!matched && hasAttr(link, 'title') && (!rawHref || rawHref === '#')) {
        innerHtml = '<div class="footnote-content">' + (attr(link, 'title') || '') + '</div>';
        matched = true;
      }

      // 变体 4：EPUB3 规范 noteref → 去文档里按 id 查
      if (!matched && epubType === 'noteref') {
        innerHtml = extractFootnoteHtml(extractTargetIdFromHref(rawHref));
        matched = !!innerHtml;
      }

      // 变体 5：多看 + 同文档 # 链接（指向别的章节不算脚注）
      if (!matched && hasClass(link, 'duokan-footnote') &&
          rawHref && rawHref.indexOf('#') !== -1) {
        var absolute = link.href || '';
        var thisUrl = String(document.baseURI || '');
        var hashAt = thisUrl.indexOf('#');
        if (hashAt >= 0) thisUrl = thisUrl.substring(0, hashAt);
        var absoluteBase = absolute.split('#')[0];
        if (absoluteBase === thisUrl || !absolute) {
          innerHtml = extractFootnoteHtml(extractTargetIdFromHref(rawHref));
          matched = !!innerHtml;
        }
      }

      if (!matched) continue;

      var rects = elementRects(link);
      for (var n = 0; n < rects.length; n++) {
        add(3, rects[n], innerHtml);
      }
    }

    // ── 形态 F：青空文库 .notes ────────────────────────────────
    // 优先级 1：.notes 常常覆盖很大一段，优先级高会抢走本该属于 <a> 的点击。
    var aozora = document.querySelectorAll
      ? document.querySelectorAll('span.notes, .notes')
      : [];
    for (var p = 0; p < aozora.length; p++) {
      var noteSpan = aozora[p];
      // 已经被前两种形态收录过的元素不要再插一遍（同一元素重复命中没意义）
      if (hasClass(noteSpan, 'duokan-footnote')) continue;

      var content = '<div class="aozora-footnote-content">' +
        String(noteSpan.innerHTML || '') + '</div>';
      var spanRects = elementRects(noteSpan);
      for (var q = 0; q < spanRects.length; q++) {
        add(1, spanRects[q], content);
      }
    }

    interactionTree = tree;
    console.log('[interaction] 脚注索引 ' + interactionItems.length + ' 条');
  }

  /// 在 (x, y) 附近 20px 内找最合适的脚注。
  ///
  /// 规则（顺序不能换）：
  /// ① 20px 容错框（手指精度 ±10px，留一倍余量；字号放大时同比放大）
  /// ② 先按 priority 降序，只保留最高一档
  /// ③ 同一档里取距离最近的；「点在矩形内」记距离 0
  function checkElementAtHelper(x, y, filter) {
    var body = document.body;
    if (!body || !interactionTree) return null;

    var bodyRect = body.getBoundingClientRect
      ? body.getBoundingClientRect()
      : { left: 0, top: 0 };
    var docX = x + (body.scrollLeft || 0) - (bodyRect.left || 0);
    var docY = y + (body.scrollTop || 0) - (bodyRect.top || 0);

    var radius = 20 * (Number(config.zoom) || 1);
    var candidates = interactionTree.query(
      makeRect(docX - radius, docY - radius, radius * 2, radius * 2),
      []
    );
    if (!candidates.length) return null;

    candidates.sort(function (a, b) { return b.priority - a.priority; });
    var topPriority = candidates[0].priority;

    var best = null;
    var minDistance = Infinity;
    // 倒序：distance < 严格小于，让「DOM 里靠后（通常在上层）」的候选优先
    for (var i = candidates.length - 1; i >= 0; i--) {
      var candidate = candidates[i];
      if (candidate.priority !== topPriority) continue;
      if (filter && !filter(candidate)) continue;
      if (!candidate.rect) continue;

      var distance;
      if (rectContains(candidate.rect, docX, docY)) {
        // 真实命中平起平坐，避免大矩形因为「到中心远」而吃亏
        distance = 0;
      } else {
        var dx = docX - (candidate.rect.x + candidate.rect.width / 2);
        var dy = docY - (candidate.rect.y + candidate.rect.height / 2);
        distance = Math.sqrt(dx * dx + dy * dy);
      }

      if (distance < minDistance) {
        minDistance = distance;
        best = candidate;
      }
    }
    return best;
  }

  /// 把命中条目的矩形换算回视口坐标，连同 HTML 一起发给 Dart。
  function reportFootnoteHit(item) {
    var body = document.body;
    if (!body) return;
    var bodyRect = body.getBoundingClientRect
      ? body.getBoundingClientRect()
      : { left: 0, top: 0 };

    var left = item.rect.x - (body.scrollLeft || 0) + (bodyRect.left || 0);
    var top = item.rect.y - (body.scrollTop || 0) + (bodyRect.top || 0);

    FlutterBridge.onFootnoteTap(
      item.data,
      left,
      top,
      item.rect.width,
      item.rect.height,
      document.baseURI || ''
    );
  }

  function elementAtPoint(x, y) {
    if (!document.elementFromPoint) return null;
    var element = document.elementFromPoint(x, y);
    // 老内核可能返回文本节点
    if (element && element.nodeType === 3) element = element.parentElement;
    return element || null;
  }

  function findLinkAt(x, y) {
    var element = elementAtPoint(x, y);
    if (!element) return null;
    return closestElement(element, 'a');
  }

  // 把当前视口（当前列）里命中的锚点报给 Dart（目录高亮用）。
  // force=false 时只在集合变化后上报，避免滚动时刷屏。
  function collectVisibleIds() {
    var height = viewportHeight();
    if (!height) return [];

    var nodes = document.querySelectorAll('[id]');
    var hits = [];
    for (var i = 0; i < nodes.length && hits.length < 20; i++) {
      var node = nodes[i];
      var tag = String(node.tagName || '').toLowerCase();
      if (tag === 'script' || tag === 'style' || tag === 'link' || tag === 'meta') continue;
      if (!document.body.contains(node)) continue;

      var rect = node.getBoundingClientRect();
      if (rect.width === 0 && rect.height === 0) continue;
      if (rect.bottom > 0 && rect.top < height) hits.push(node.id);
    }
    return hits;
  }

  function detectActiveAnchor() {
    if (!document.body || currentAnchors.length === 0) return [];

    var threshold = 50;
    var body = document.body;
    var pos = config.direction === 1
      ? (body.scrollTop || 0)
      : (body.scrollLeft || 0);

    var active = [];
    var lastPassed = 'top';

    for (var i = 0; i < currentAnchors.length; i++) {
      var anchorId = currentAnchors[i];

      // 'top' 是 Dart 侧给「没锚点的目录项」补的默认值，
      // 正文里通常不存在 id="top" 的元素，所以单独判定。
      if (anchorId === 'top') {
        if (pos < threshold) active.push('top');
        continue;
      }

      var element = document.getElementById(anchorId);
      if (!element) continue;

      var rect = element.getBoundingClientRect();
      if (config.direction === 1) {
        if (rect.top < threshold && rect.bottom > threshold) active.push(anchorId);
        if (rect.top < threshold) lastPassed = anchorId;
      } else {
        if (rect.left < threshold && rect.right > threshold) active.push(anchorId);
        if (rect.left < threshold) lastPassed = anchorId;
      }
    }

    // 一个都没跨过？用「最后一个已经越过的锚点」兜底，
    // 否则从章首往下滚一点点，高亮会突然消失。
    if (active.length === 0 && lastPassed) active.push(lastPassed);
    return active;
  }

  function reportAnchors(force) {
    if (!document.body) return;

    var hits = currentAnchors.length > 0
      ? detectActiveAnchor()
      : collectVisibleIds();

    var next = hits.join('|');
    if (!force && next === activeAnchors.join('|')) return;
    activeAnchors = hits;
    FlutterBridge.onScrollAnchors(hits);
  }

  function pageStep() {
    return config.direction === 1
      ? config.safeHeight + config.columnGap
      : config.safeWidth + config.columnGap;
  }

  function contentSpan() {
    var body = document.body;
    if (!body) return 0;
    return config.direction === 1 ? body.scrollHeight : body.scrollWidth;
  }

  /// ① 总页数
  function calculatePageCount() {
    var body = document.body;
    if (!body) return 1;

    var span = contentSpan();
    var step = pageStep();
    if (!span || !step) return 1;

    var bySpan = Math.round((span + config.columnGap) / step);

    var maxScroll = config.direction === 1
      ? body.scrollHeight - body.clientHeight
      : body.scrollWidth - body.clientWidth;
    var byScroll = Math.floor(Math.max(0, maxScroll) / step) + 1;

    if (Math.abs(bySpan - byScroll) > 1) {
      console.warn('[pagination] 页数不一致', {
        bySpan: bySpan,
        byScroll: byScroll,
        span: span,
        step: step,
        maxScroll: maxScroll,
      });
    }
    return Math.max(1, Math.min(bySpan, byScroll + 1));
  }

  /// ② 页码 → 滚动偏移
  function calculateScrollOffset(pageIndex) {
    return pageIndex * pageStep();
  }

  /// ③ 滚动偏移 → 页码
  function calculateCurrentPageIndex() {
    var body = document.body;
    if (!body) return 0;
    var pos = config.direction === 1
      ? (body.scrollTop || 0)
      : (body.scrollLeft || 0);
    var step = pageStep();
    if (!step) return 0;

    var page = Math.round((pos + config.columnGap) / step);
    // 窄屏上 (pos + G) 可能四舍五入到 count（多出一页），夹回合法范围
    var count = calculatePageCount();
    return Math.max(0, Math.min(page, count - 1));
  }

  /// 滚动到指定页（不带动画！翻页动画由 Flutter 层做）
  function scrollToPage(pageIndex) {
    var body = document.body;
    if (!body) return;
    var step = pageStep();
    var offset = calculateScrollOffset(pageIndex);
    try {
      if (config.direction === 1) {
        body.scrollTo({ top: offset, left: 0, behavior: 'auto' });
      } else {
        body.scrollTo({ top: 0, left: offset, behavior: 'auto' });
      }
    } catch (e) {
      // 老内核不支持 scrollTo 的 options 对象
      if (config.direction === 1) {
        body.scrollTop = offset;
        body.scrollLeft = 0;
      } else {
        body.scrollLeft = offset;
        body.scrollTop = 0;
      }
    }
    if (!step) console.warn('[pagination] pageStep 为 0，检查 safeWidth/Height');
  }

  // ─────────────────────────────────────────────────────────────
  // ⑥ 配置 / 主题
  // ─────────────────────────────────────────────────────────────
  function mergeConfig(next) {
    if (!next) return;
    for (var key in next) {
      if (Object.prototype.hasOwnProperty.call(next, key)) {
        config[key] = next[key];
      }
    }
  }

  function applyConfig() {
    var root = document.documentElement;
    if (!root) return;

    // safeWidth/Height 为 0 时不写：那意味着 Dart 的 LayoutBuilder
    // 还没拿到真实尺寸，写进去会把页面压成 0 宽。
    // 判断用 !== undefined/null 而不是 truthy：0 是「有效但不该写入」的值，
    // 必须和「没传」区分开，否则 NaN / 字符串拼出 "undefinedpx"。
    if (config.safeWidth !== undefined && config.safeWidth !== null &&
        Number(config.safeWidth) > 0) {
      root.style.setProperty('--reader-safe-width', config.safeWidth + 'px');
    }
    if (config.safeHeight !== undefined && config.safeHeight !== null &&
        Number(config.safeHeight) > 0) {
      root.style.setProperty('--reader-safe-height', config.safeHeight + 'px');
    }
    // 0 是合法值（分页模式下就该是 0），不能用 truthy 判断跳过。
    if (config.columnGap !== undefined && config.columnGap !== null) {
      root.style.setProperty('--reader-column-gap', config.columnGap + 'px');
    }
    if (config.padTop !== undefined && config.padTop !== null) {
      root.style.setProperty('--reader-pad-top', config.padTop + 'px');
    }
    if (config.padLeft !== undefined && config.padLeft !== null) {
      root.style.setProperty('--reader-pad-left', config.padLeft + 'px');
    }
    if (config.zoom) {
      root.style.setProperty('--reader-zoom', config.zoom);
    }
    // 基准字号：真正渲染的字号 = 基准 × zoom，
    // 乘法交给 CSS 的 calc（见 reader_style.dart 的 body 规则）。
    if (config.fontSize) {
      root.style.setProperty('--reader-font-size', config.fontSize + 'px');
    }

    if (config.lineHeight) {
      root.style.setProperty('--reader-line-height', String(config.lineHeight));
    }
    if (config.paragraphSpacing !== undefined && config.paragraphSpacing !== null) {
      root.style.setProperty(
        '--reader-para-spacing',
        config.paragraphSpacing + 'em'
      );
    }
    if (config.textIndent !== undefined && config.textIndent !== null) {
      root.style.setProperty('--reader-text-indent', config.textIndent + 'em');
    }
    if (config.textAlign) {
      root.style.setProperty('--reader-text-align', config.textAlign);
    }
    // 空串 = 用户选了"系统"：保持 CSS 默认栈，不覆盖。
    if (config.fontFamily) {
      root.style.setProperty('--reader-font-family', config.fontFamily);
    }
  }

  function applyTheme(theme) {
    if (!theme) return;
    var body = document.body;
    var root = document.documentElement;

    // 颜色同时写进 CSS 变量 —— 书里自己的规则（边框、引用块等）
    // 只要引用了变量就会跟着换，而不只是 body 那一层。
    if (root) {
      if (theme.surfaceColor) {
        root.style.setProperty('--reader-surface', theme.surfaceColor);
      }
      if (theme.textColor) {
        root.style.setProperty('--reader-text', theme.textColor);
      }
    }

    if (theme.surfaceColor && body) {
      // body 的 background 被分页 CSS 设成 transparent!important，
      // 纸色由 Flutter 的容器负责；这里保留是为非分页降级路径。
      body.style.background = theme.surfaceColor;
    }
    if (theme.textColor && body) {
      body.style.color = theme.textColor;
    }

  }

  function whenLayoutStable(callback) {
    var settled = false;
    function finish() {
      if (settled) return;
      settled = true;
      afterPaint(callback);
    }

    try {
      if (document.fonts && document.fonts.ready &&
          typeof document.fonts.ready.then === 'function') {
        document.fonts.ready.then(finish, finish);
      } else {
        finish();
      }
    } catch (e) {
      finish();
    }
    // 字体 Promise 在某些 WebView 上可能永远不 resolve：给个上限
    window.setTimeout(finish, 600);
  }

  function checkTapElementAt(x, y) {
    x = Number(x);
    y = Number(y);
    if (!isFinite(x) || !isFinite(y)) return 'none';

    // ① 脚注（20px 容错 + 优先级 + 最近）
    var hit = checkElementAtHelper(x, y, function (candidate) {
      return candidate.type === 'footnote';
    });
    if (hit) {
      reportFootnoteHit(hit);
      return 'footnote';
    }

    var element = elementAtPoint(x, y);

    // ② 链接
    var anchor = element ? closestElement(element, 'a') : null;
    if (anchor) {
      var href = anchor.getAttribute('href') || '';
      if (!href) {
        FlutterBridge.onTap(x, y);
        return 'tap';
      }

      // 纯章内锚点（href="#note1"）不产生顶层导航，交给浏览器自己滚；
      // 滚动结束后由 reportAnchors 同步状态。
      if (href.charAt(0) === '#') {
        afterPaint(function () { reportAnchors(true); });
        return 'anchor';
      }

      FlutterBridge.onLinkTap(anchor.href || href, x, y);
      return 'link';
    }

    // ③ 页面自带的控件（音视频、表单、折叠块）不抢它的点击
    if (element &&
        closestElement(element, 'button,input,textarea,select,audio,video,summary')) {
      return 'control';
    }

    // 图片单击按「空白处」处理：角落区域仍然可以翻页
    FlutterBridge.onTap(x, y);
    return 'tap';
  }

  // ─────────────────────────────────────────────────────────────
  // ⑧ 长按图片
  //
  // 手指按住 500ms 且位移 < 10px 才算长按；触发后抑制随后的 click，
  // 否则「长按图片」会顺带被当成一次翻页点击。
  // ─────────────────────────────────────────────────────────────
  var pressTimer = null;
  var pressTarget = null;
  var pressOrigin = null;

  function cancelLongPress() {
    if (pressTimer) {
      clearTimeout(pressTimer);
      pressTimer = null;
    }
    pressTarget = null;
    pressOrigin = null;
  }

  function startLongPress(target, x, y) {
    cancelLongPress();
    // 老内核的 touch/click target 可能是文本节点：先上提到元素
    if (target && target.nodeType === 3) target = target.parentElement;
    var image = closestElement(target, 'img');
    if (!image) return;

    pressTarget = image;
    pressOrigin = { x: x, y: y };
    pressTimer = setTimeout(function () {
      pressTimer = null;
      var current = pressTarget;
      pressTarget = null;
      pressOrigin = null;
      if (!current) return;

      var rect = current.getBoundingClientRect();
      suppressClickUntil = Date.now() + 800;
      FlutterBridge.onImageLongPress(
        current.currentSrc || current.src || '',
        rect.left,
        rect.top,
        rect.width,
        rect.height
      );
    }, LONG_PRESS_MS);
  }

  function handlePressMove(x, y) {
    if (!pressOrigin) return;
    var dx = x - pressOrigin.x;
    var dy = y - pressOrigin.y;
    if (dx * dx + dy * dy > LONG_PRESS_MOVE_LIMIT_SQ) cancelLongPress();
  }

  var touchTracker = null;

  function onTouchStart(event) {
    if (!event.touches || event.touches.length !== 1) return;
    var touch = event.touches[0];
    touchTracker = {
      startX: touch.clientX,
      startY: touch.clientY,
      x: touch.clientX,
      y: touch.clientY,
      startedAt: Date.now(),
      moved: false,
    };
    startLongPress(event.target, touch.clientX, touch.clientY);
  }

  function onTouchMove(event) {
    if (!touchTracker || !event.touches || event.touches.length !== 1) return;
    var touch = event.touches[0];
    var dx = touch.clientX - touchTracker.startX;
    var dy = touch.clientY - touchTracker.startY;
    touchTracker.x = touch.clientX;
    touchTracker.y = touch.clientY;
    if (Math.abs(dx) > 10 || Math.abs(dy) > 10) touchTracker.moved = true;

    // 移动了就不再算长按（手指按住不动才算）
    handlePressMove(touch.clientX, touch.clientY);
  }

  function onTouchEnd() {
    cancelLongPress();
    var tracker = touchTracker;
    touchTracker = null;
    if (!tracker) return;

    var dx = tracker.x - tracker.startX;
    var dy = tracker.y - tracker.startY;
    var elapsed = Date.now() - tracker.startedAt;

    if (!tracker.moved || elapsed <= 0 || elapsed > 800) return;
    if (Math.abs(dx) < SWIPE_MIN_DISTANCE) return;
    if (Math.abs(dx) <= Math.abs(dy)) return; // 竖向手势不抢

    var velocity = (dx / elapsed) * 1000; // px/s
    if (Math.abs(velocity) < SWIPE_MIN_VELOCITY) return;

    // 吞掉随后的 click，避免同一次滑动又触发翻页点击
    suppressClickUntil = Date.now() + 500;
    FlutterBridge.onSwipe(velocity);
  }

  // ─────────────────────────────────────────────────────────────
  // ⑩ 下行 API：Dart 通过 window.readerApi.xxx(token, ...) 调用
  // 约定：第一个参数永远是 token（除非明确无 token）；
  // 做完必须回 onEventFinished(token)。
  // ─────────────────────────────────────────────────────────────
  var api = {
    // Dart 初始化时调一次，把字体/主题/分页配置传进来
    init: function (cfg) {
      mergeConfig(cfg);
      applyConfig();
      applyTheme(cfg);
    },

    // 换主题 / 改字号 / 转屏：一次把颜色和尺寸都下发，浏览器只重排一次
    updateTheme: function (token, theme) {
      mergeConfig(theme);
      applyConfig();
      applyTheme(theme);

      // 重排是异步的：双 rAF 之后再算页数，否则读到旧布局
      afterPaint(function () {
        buildInteractionMap();

        var count = calculatePageCount();
        var page = calculateCurrentPageIndex();
        lastReportedPage = page;
        FlutterBridge.onPageCountReady(count);
        FlutterBridge.onPageChanged(page);
        reportAnchors(true);
        FlutterBridge.onEventFinished(token);
      });
    },

    // 跳到指定页并等它真正生效
    jumpToPage: function (token, pageIndex) {
      var count = calculatePageCount();
      var target = Number(pageIndex);
      if (!isFinite(target)) target = 0;
      target = Math.max(0, Math.min(Math.round(target), count - 1));

      scrollToPage(target);
      afterPaint(function () {
        var actual = calculateCurrentPageIndex();
        lastReportedPage = actual;
        FlutterBridge.onPageChanged(actual);
        reportAnchors(true);
        FlutterBridge.onEventFinished(token);
      });
    },

    // 等页面渲染完成（翻页动画之前先等一帧）
    waitForRender: function (token) {
      afterPaint(function () {
        FlutterBridge.onEventFinished(token);
      });
    },

    // 把当前状态报给 Dart（返回端是事件，不是 return 值）
    reportState: function (token) {
      whenLayoutStable(function () {
        buildInteractionMap();

        var count = calculatePageCount();
        var page = calculateCurrentPageIndex();
        lastReportedPage = page;
        FlutterBridge.onPageCountReady(count);
        FlutterBridge.onPageChanged(page);
        reportAnchors(true);
        nextFrame(function () {
          FlutterBridge.onEventFinished(token);
        });
      });
    },

    // 按比例恢复位置（ratio 在 0..1）
    restoreScrollPosition: function (token, ratio) {
      var r = Number(ratio);
      if (!isFinite(r)) r = 0;
      r = Math.max(0, Math.min(1, r));

      var count = calculatePageCount();
      FlutterBridge.onPageCountReady(count);

      // ratio = 1.0 时会算到 count，jumpToPage 里会 clamp 到 count - 1
      var pageIndex = Math.round(r * count);
      api.jumpToPage(token, pageIndex);
    },

    // 设置当前章节要监视的目录锚点。
    // 每次换章 / 打开书时由 Dart 下发；JS 只在锚点集合变化后才上报。
    setAnchors: function (anchors) {
      // 不用 Array.isArray：跨 realm（比如单测的假 DOM）拿到的数组
      // 可能过不了这一关；有 length 就按数组切片，兼容性更好。
      currentAnchors = (anchors && typeof anchors.length === 'number')
        ? Array.prototype.slice.call(anchors, 0, 300)
        : [];
      activeAnchors = [];
      afterPaint(function () {
        reportAnchors(true);
      });
    },

    scrollToAnchor: function (token, anchor) {
      var id = String(anchor || 'top');
      if (id === 'top') {
        api.jumpToPage(token, 0);
        return;
      }

      var element = document.getElementById(id);
      var body = document.body;
      var step = pageStep();
      if (!element || !body || !step) {
        api.jumpToPage(token, 0);
        return;
      }

      var rect = element.getBoundingClientRect();
      var absolute = config.direction === 1
        ? rect.top + (body.scrollTop || 0)
        : rect.left + (body.scrollLeft || 0);
      var page = Math.floor(absolute / step);
      api.jumpToPage(token, page);
    },

    extractExcerptAtAnchor: function (anchorId, maxLength) {
      var id = String(anchorId || '');
      if (!id) return '';

      var el = document.getElementById(id);
      if (!el) return '';

      var text = (el.textContent || '').replace(/\s+/g, ' ').trim();
      if (!text && el.nextElementSibling) {
        text = (el.nextElementSibling.textContent || '')
          .replace(/\s+/g, ' ')
          .trim();
      }

      var max = Number(maxLength);
      if (!isFinite(max) || max <= 0) max = 120;
      if (text.length <= max) return text;
      return text.substring(0, max) + '…';
    },

    // 检查 (x, y) 有没有可交互元素。
    // 文档点击监听器走的是同一个函数，保证「API 调用」和「手指点击」行为一致。
    checkTapElementAt: function (x, y) {
      return checkTapElementAt(x, y);
    },

    // 调试：打印脚注索引的条目数 / 优先级 / 位置。
    // 真机上「点了没反应」时先看这里：0 条 = 扫描没命中形态，
    // 有条目但点不中 = 坐标换算错了（滚动偏移 / padding）。
    debugInteraction: function () {
      var parts = [];
      for (var i = 0; i < interactionItems.length; i++) {
        var item = interactionItems[i];
        parts.push(
          item.priority + ':' +
          Math.round(item.rect.x) + ',' + Math.round(item.rect.y) +
          ' ' + String(item.data).slice(0, 24)
        );
      }
      console.log('[interaction] ' + interactionItems.length + ' 条  ' +
        parts.join(' | '));
    },

    // 调试：打印一组分页几何数字。
    // pageCount 不对时，先看 scrollWidth / clientWidth / scrollLeft。
    debugPagination: function () {
      var body = document.body;
      var data = {
        safeWidth: config.safeWidth,
        safeHeight: config.safeHeight,
        gap: config.columnGap,
        scrollWidth: body ? body.scrollWidth : 0,
        clientWidth: body ? body.clientWidth : 0,
        scrollLeft: body ? body.scrollLeft : 0,
        pageCount: calculatePageCount(),
        currentPage: calculateCurrentPageIndex(),
      };
      // 浏览器实际算出来的几何值 —— 用来确认「一屏一列」是否成立。
      // bodyW 应等于 safeWidth；colWidth 应等于 bodyW；
      // 若 bodyW ≈ safeWidth × 2，就是一屏被排成两列的直接证据。
      // 这段是纯诊断，精简内核 / 单测假 DOM 可能没有这些 API，
      // 不能让它把整条日志打挂。
      try {
        var root = document.documentElement;
        var cs = body ? getComputedStyle(body) : null;
        var bs = body ? body.getBoundingClientRect() : null;
        var rs = root ? root.getBoundingClientRect() : null;
        data.bodyW = bs ? Math.round(bs.width) : -1;
        data.htmlW = rs ? Math.round(rs.width) : -1;
        data.colWidth = cs ? cs.columnWidth : 'n/a';
        data.colCount = cs ? cs.columnCount : 'n/a';
        data.innerW = window.innerWidth;
        data.dpr = window.devicePixelRatio;
      } catch (e) {
        data.geoError = String(e);
      }
      console.log('[pagination]', JSON.stringify(data));
    },

    // 给 Dart 调试用：在 JS 里打个日志
    ping: function (token, msg) {
      console.log('[readerApi] ping: ' + msg);
      FlutterBridge.onEventFinished(token);
    },
  };

  var scrollTimer = null;

  function onBodyScroll() {
    if (scrollTimer) clearTimeout(scrollTimer);
    scrollTimer = setTimeout(function () {
      nextFrame(function () {
        var page = calculateCurrentPageIndex();
        if (page !== lastReportedPage) {
          lastReportedPage = page;
          FlutterBridge.onPageChanged(page);
        }
        reportAnchors(false);
      });
    }, 150);
  }

  function bindBodyScroll() {
    var body = document.body;
    if (!body || body.__catnapScrollBound) return;
    body.__catnapScrollBound = true;
    body.addEventListener('scroll', onBodyScroll, { passive: true });
  }

  // 控制器注入在 <head>，执行时 body 还不存在 —— 等 DOM 解析完再绑。
  if (document.body) {
    bindBodyScroll();
  } else {
    document.addEventListener('DOMContentLoaded', bindBodyScroll, false);
  }

  // ─────────────────────────────────────────────────────────────
  // ⑫ 点击 / 视口变化 / 触摸
  // ─────────────────────────────────────────────────────────────

  // 点击：先把「点到了什么」判定完，再决定要不要拦原生导航。
  //
  // 顺序很重要：
  // ① 脚注 → 必须 preventDefault。它的 href 常常就是 "#fn1"，
  // 不拦的话浏览器会跳到章末，用户还得自己翻回来。
  // ② 链接 → 必须 preventDefault。否则 WebView 自己导航，界面被顶掉、
  // 两端状态立刻不一致。
  // ③ 纯章内锚点 → 放行浏览器原生滚动（唯一例外）。
  // ④ 普通点击 → 不拦（没有导航可拦）。
  document.addEventListener('click', function (event) {
    if (event.defaultPrevented) return;

    // 长按图片 / 横滑刚结束：吞掉这次 click
    if (Date.now() < suppressClickUntil) {
      event.preventDefault();
      return;
    }

    // 老内核的 click target 可能是文本节点：先上提到元素
    var target = event.target;
    if (target && target.nodeType === 3) target = target.parentElement;

    // 书内脚本链接一律禁掉（来源不可信的 EPUB 不该在阅读器里执行代码）
    var anchor = closestElement(target, 'a');
    if (anchor) {
      var href = anchor.getAttribute('href') || '';
      if (href.toLowerCase().indexOf('javascript:') === 0) {
        event.preventDefault();
        return;
      }
    }

    var result = checkTapElementAt(event.clientX, event.clientY);
    if (result === 'footnote' || result === 'link') {
      event.preventDefault();
    }
  }, false);

  // 视口变化：转屏 / 分屏 / 折叠屏。
  // 去抖 120ms；真正的重排由 Dart 收到事件后重新下发配置。
  var lastWidth = window.innerWidth;
  var lastHeight = window.innerHeight;
  var resizeTimer = null;
  window.addEventListener('resize', function () {
    if (window.innerWidth === lastWidth && window.innerHeight === lastHeight) return;
    lastWidth = window.innerWidth;
    lastHeight = window.innerHeight;

    if (resizeTimer) clearTimeout(resizeTimer);
    resizeTimer = setTimeout(function () {
      FlutterBridge.onViewportResize();
      reportAnchors(true);
    }, 120);
  }, { passive: true });

  // 触摸：长按 + 横滑（两条判定共用一个 touchstart）
  document.addEventListener('touchstart', onTouchStart, { passive: true });
  document.addEventListener('touchmove', onTouchMove, { passive: true });
  document.addEventListener('touchend', onTouchEnd, { passive: true });
  document.addEventListener('touchcancel', function () {
    cancelLongPress();
    touchTracker = null;
  }, { passive: true });

  // 长按：桌面 / Chrome DevTools 调试
  document.addEventListener('mousedown', function (event) {
    if (event.button === 0) startLongPress(event.target, event.clientX, event.clientY);
  });
  document.addEventListener('mousemove', function (event) {
    handlePressMove(event.clientX, event.clientY);
  });
  document.addEventListener('mouseup', cancelLongPress);

  // ─────────────────────────────────────────────────────────────
  // ⑬ 挂到 window 上
  // - 统一命名空间，避免和书里自带的全局变量撞名
  // - Dart 侧只检查一个对象是否存在
  // ─────────────────────────────────────────────────────────────
  window.readerApi = api;
  window.FlutterBridge = FlutterBridge;

  console.log('[readerApi] 控制器已注入');
})();
''';
