import 'dart:convert';

import 'reader_api.dart' show ReaderThemePayload;
import 'webview_bridge.dart';

/// Dart 侧的强类型镜像：对应骨架页里的 `window.frameApi`。
///
/// 与 `ReaderApi`（旧单文档控制器）同构，都走 [WebViewBridge] 的 token 机制：
/// - 需要等「重排/落位后才放行闸门」的用 `callAndWait`；
/// - 无返回、无时序依赖的用 `call`（发后不管）；
/// - 要取返回值的用 `evaluateResult`。
/// `init` 的探针结果，字段与 `frame_script.dart` 的 `init` 一一对应。
///
/// 用它替代"返回一个 css 长度数字"：长度 0 既可能是传参为空，也可能是脚本
/// 没执行或 cfg 解析失败，只有探针能把四种情况区分开（S2-01 的目的）。
class FrameInitProbe {
  const FrameInitProbe({
    required this.ok,
    required this.hasApi,
    required this.cssLen,
    required this.cfgOk,
    required this.err,
    this.raw,
  });

  /// JS 侧 `init` 是否走完 try 块。
  final bool ok;

  /// `window.frameApi` 当时是否存在（false = 脚本未执行或抛错）。
  final bool hasApi;

  /// JS 实际持有的 CSS 长度（含父页内联副本）。
  final int cssLen;

  /// `JSON.parse(cfgJson)` 是否成功。
  final bool cfgOk;

  /// JS 异常信息，空串表示无异常。
  final String err;

  /// 平台返回的原始值，便于排查"返回值被吞"。
  final Object? raw;

  /// CSS 非空 + cfg 解析成功才算健康；几何不正即由此判定。
  bool get isHealthy => ok && hasApi && cfgOk && cssLen > 0;

  @override
  String toString() =>
      'ok=$ok hasApi=$hasApi cssLen=$cssLen cfgOk=$cfgOk'
      '${err.isEmpty ? '' : ' err=$err'}';
}

/// 一次命中判定的结果（S2-06）。
///
/// `kind` 取值：`footnote` / `link` / `anchor`（同章 `#id`）/ `image` / `none`。
/// `link.href` 是子文档解析后的绝对地址（epub:// 或 http(s)），
/// 直接交给 `LinkHandlingMixin` 分流，不需要渲染层再判断内外链。
class FrameTapHit {
  const FrameTapHit({
    required this.kind,
    this.href = '',
    this.rawHref = '',
    this.html = '',
    this.src = '',
    this.left = 0,
    this.top = 0,
    this.width = 0,
    this.height = 0,
    this.err = '',
  });

  final String kind;
  final String href;
  final String rawHref;
  final String html;
  final String src;
  final double left;
  final double top;
  final double width;
  final double height;
  final String err;

  bool get isNone => kind == 'none';
  bool get isLink => kind == 'link';
  bool get isAnchor => kind == 'anchor';
  bool get isFootnote => kind == 'footnote';
  bool get isImage => kind == 'image';

  /// 同章锚点目标 id（去掉前导 `#`）。
  String get anchorId =>
      rawHref.startsWith('#') ? rawHref.substring(1) : href.split('#').last;

  @override
  String toString() =>
      'FrameTapHit($kind href=$href src=$src rect=$left,$top,$width,$height'
      '${err.isEmpty ? '' : ' err=$err'})';
}

class FrameApi {
  final WebViewBridge _bridge;

  FrameApi(this._bridge);

  static String _jsNum(num v) {
    if (v.isFinite) return '$v';
    return '0';
  }

  /// 下发配置与 CSS（骨架页 onLoadStop 后调一次；不碰 DOM，纯存储）。
  ///
  /// 返回探针而非裸长度：`cssLen=0` 只说明"初始化没拿到 CSS"，**不能**直接
  /// 断定传参是空串——以下四种都会得到 0：
  ///   a. `window.frameApi` 尚未定义（脚本没执行/执行报错）；
  ///   b. `JSON.parse(cfgJson)` 抛异常（cfg 里出现非有限数等）；
  ///   c. css 参数确实为空，且父页 `#reader-frame-base` 也取不到；
  ///   d. 平台把求值结果返回成 null（JS 异常时很常见）。
  ///
  /// 排查与修复顺序见迁移手册 §3.1 / §3.2；推荐方案 A 是把 CSS 内联进骨架，
  /// 本方法第二个参数传空串即可，JS 会回退读父页 DOM。
  Future<FrameInitProbe> init(Map<String, Object?> cfg, String cssText) async {
    // 必须双重 encode：jsonEncode(cfg) 得到的是 JSON **文本**，再 encode 一次
    // 才会变成 JS 字符串字面量。只 encode 一次会嵌入成对象字面量，
    // JS 侧 JSON.parse 收到的就是 "[object Object]"（Stage 2 卡点的真正原因）。
    final cfgJson = jsonEncode(cfg);
    final js =
        'window.frameApi.init(${jsonEncode(cfgJson)}, ${jsonEncode(cssText)})';
    final raw = await _bridge.evaluateResult(js);
    final map = _asProbeMap(raw);
    if (map == null) {
      return FrameInitProbe(
        ok: false,
        hasApi: false,
        cssLen: 0,
        cfgOk: false,
        err: '无法解析 init 返回值',
        raw: raw,
      );
    }
    int asInt(Object? v) {
      if (v is int) return v;
      if (v is num) return v.round();
      if (v is String) return int.tryParse(v.trim()) ?? 0;
      return 0;
    }

    return FrameInitProbe(
      ok: map['ok'] == true,
      hasApi: map['hasApi'] == true,
      cssLen: asInt(map['cssLen']),
      cfgOk: map['cfgOk'] == true,
      err: (map['err'] ?? '').toString(),
      raw: raw,
    );
  }

  /// 探针可能以 Map 或 JSON 字符串形式返回（部分平台会再编码一层）。
  static Map<String, Object?>? _asProbeMap(Object? raw) {
    if (raw is Map) {
      return raw.map((k, v) => MapEntry(k.toString(), v));
    }
    if (raw is! String) return null;
    var text = raw.trim();
    if (text.length >= 2 && text.startsWith('"') && text.endsWith('"')) {
      try {
        final inner = jsonDecode(text);
        if (inner is String) text = inner.trim();
      } catch (_) {}
    }
    if (!text.startsWith('{')) return null;
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map) {
        return decoded.map((k, v) => MapEntry(k.toString(), v));
      }
    } catch (_) {}
    return null;
  }

  /// 命中判定（S2-06）。坐标是 Flutter 侧局部坐标，与子文档视口 1:1。
  Future<FrameTapHit> checkTapElementAt(double x, double y) async {
    final js =
        'window.frameApi.checkTapElementAt(${_jsNum(x)}, ${_jsNum(y)})';
    final raw = await _bridge.evaluateResult(js);
    final map = _asProbeMap(raw);
    if (map == null) {
      return FrameTapHit(kind: 'none', err: '命中结果解析失败');
    }
    double number(Object? v) {
      if (v is num) return v.toDouble();
      if (v is String) return double.tryParse(v) ?? 0;
      return 0;
    }

    final rect = map['rect'];
    final r = rect is Map ? rect : const <String, Object?>{};
    return FrameTapHit(
      kind: (map['kind'] ?? 'none').toString(),
      href: (map['href'] ?? '').toString(),
      rawHref: (map['rawHref'] ?? '').toString(),
      html: (map['html'] ?? '').toString(),
      src: (map['src'] ?? '').toString(),
      left: number(r['left']),
      top: number(r['top']),
      width: number(r['width']),
      height: number(r['height']),
      err: (map['err'] ?? '').toString(),
    );
  }

  /// 书签摘要（S2-09）：与旧层一致，压缩空白并在超长时截断加省略号。
  Future<String> excerptAtAnchor(String anchor, {int maxLength = 120}) async {
    final raw = await _bridge.evaluateResult(
      'window.frameApi.excerptAtAnchor(${jsonEncode(anchor)}, $maxLength)',
    );
    return raw is String ? raw : '';
  }

  /// 加载章节并等它报完页数（2s token 超时；超时不抛，靠调用方判断）。
  Future<void> loadFrame(String url) => _bridge.callAndWait(
    (t) => 'window.frameApi.loadFrame($t, ${jsonEncode(url)})',
    2000,
  );

  /// 进入/退出降级态（Stage 4B-④）：降级后改单列纵向滚动。
  /// 释放非当前帧（prev/next/temp），用于系统内存压力。
  Future<void> releaseIdle() => _bridge.callAndWait(
    (t) => 'window.frameApi.releaseIdle($t)',
    1500,
  );

  Future<void> setDegraded(bool flag) => _bridge.callAndWait(
    (t) => 'window.frameApi.setDegraded($t, ${flag ? 'true' : 'false'})',
    2000,
  );

  /// 降级态下的滚动手势；普通分页态 JS 会忽略。
  Future<void> scrollBy(double dy) => _bridge.callAndWait(
    (t) => 'window.frameApi.scrollBy($t, ${_jsNum(dy)})',
    1000,
  );

  /// 等待可渲染（字体 + 图片 + 双 rAF，600ms 兜底）。
  Future<void> waitForRender() => _bridge.callAndWait(
    (t) => 'window.frameApi.waitForRender($t)',
    2000,
  );

  /// 三帧装载（Stage 3）：prev/curr/next 并行预热，收敛后按 curr 上报页数。
  /// 超时给到 25s：三帧里可能有一章很大，单帧 6s 会误杀（实测踩过）。
  Future<void> loadCarousel({
    required String prevUrl,
    required String currUrl,
    required String nextUrl,
  }) => _bridge.callAndWait(
    (t) =>
        'window.frameApi.loadCarousel($t, ${jsonEncode(prevUrl)}, '
        '${jsonEncode(currUrl)}, ${jsonEncode(nextUrl)})',
    25000,
  );

  /// 轮播一步：dir>0 前进。只改 id 与层级，不搬内容。
  Future<void> cycleFrames(int dir) => _bridge.callAndWait(
    (t) => 'window.frameApi.cycleFrames($t, $dir)',
    3000,
  );

  /// 单槽补载（切走后把新的 next 填上）。
  Future<void> loadSlot(String slot, String url) => _bridge.callAndWait(
    (t) =>
        'window.frameApi.loadSlot($t, ${jsonEncode(slot)}, ${jsonEncode(url)})',
    15000,
  );

  /// 单槽定位；page < 0 表示末页（切槽后把 prev 拉回末页）。
  Future<void> goSlotToPage(String slot, int page) => _bridge.callAndWait(
    (t) =>
        'window.frameApi.goSlotToPage($t, ${jsonEncode(slot)}, $page)',
    2000,
  );

  Future<void> goToPage(int page) => _bridge.callAndWait(
    (t) => 'window.frameApi.goToPage($t, $page)',
    1000,
  );

  Future<void> updateTheme(ReaderThemePayload theme) => _bridge.callAndWait(
    (t) =>
        'window.frameApi.updateTheme($t, ${jsonEncode(jsonEncode(theme.toJson()))})',
    10000,
  );

  Future<void> restoreScrollRatio(double ratio) => _bridge.callAndWait(
    (t) => 'window.frameApi.restoreScrollRatio($t, ${_jsNum(ratio.clamp(0.0, 1.0))})',
    1000,
  );

  Future<void> scrollToAnchor(String anchor) => _bridge.callAndWait(
    (t) => 'window.frameApi.scrollToAnchor($t, ${jsonEncode(anchor)})',
    1000,
  );

  Future<void> setAnchors(List<String> anchors) =>
      _bridge.evaluate('window.frameApi.setAnchors(${jsonEncode(anchors)})');

  /// 取几何（同步返回，不 token）。返回值形态随内核而异：Map 或 JSON 字符串。
  Future<Object?> debugGeometry() =>
      _bridge.evaluateResult('window.frameApi.debugGeometry()');
}
