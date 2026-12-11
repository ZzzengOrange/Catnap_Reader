// 探针结果模型与判定（**纯 Dart**，不 import flutter）。
//
// 为什么单独成文件：本机 `flutter test` 起不来（WebSocketException），
// 而这里有真正的判定逻辑（缺字段要判 fail、⑥ 的三条前置条件），必须能被自动验证。
// 纯 Dart 就能用 `dart run tool/verify_probe_result.dart` 跑真值表。
//
// 分工：JS 侧只负责"测"，产出布尔与数字；本文件负责"判"，把 payload 变成可读结论。
// 缺字段一律 fail —— 绝不能因为读不到就当通过。

import 'dart:convert';

/// 单条判据的结论。
enum ProbeVerdict { pass, fail, skip }

/// 单条判据。
class ProbeResult {
  const ProbeResult({
    required this.seq,
    required this.id,
    required this.name,
    required this.verdict,
    required this.detail,
  });

  /// 第几跑（1 = 第一个样章，2 = 第二个样章）
  final int seq;

  /// 判据编号：a1..a6 / b1..b6
  final String id;

  /// 人类可读的名字
  final String name;

  final ProbeVerdict verdict;

  /// 必须带数字，便于事后复算
  final String detail;

  bool get isPass => verdict == ProbeVerdict.pass;
  bool get isFail => verdict == ProbeVerdict.fail;
  bool get isSkip => verdict == ProbeVerdict.skip;
}

/// 汇总门禁。
class ProbeGate {
  const ProbeGate({
    required this.pass,
    required this.fail,
    required this.skip,
    required this.notCovered,
  });

  final int pass;
  final int fail;
  final int skip;

  /// 明确"没覆盖到"的项（例如样书缺 .html 章节），不允许悄悄略过
  final List<String> notCovered;

  bool get ok => fail == 0;

  static ProbeGate compute(List<ProbeResult> all) {
    var p = 0, f = 0, s = 0;
    for (final r in all) {
      switch (r.verdict) {
        case ProbeVerdict.pass:
          p++;
        case ProbeVerdict.fail:
          f++;
        case ProbeVerdict.skip:
          s++;
      }
    }
    // skip 的原因从 detail 里收集，保证"没测"和"通过"不会被混为一谈
    final skipped = <String>[];
    for (final r in all) {
      if (r.isSkip) skipped.add('${r.id}: ${r.detail}');
    }
    return ProbeGate(pass: p, fail: f, skip: s, notCovered: skipped);
  }

  @override
  String toString() =>
      'GATE ${ok ? 'PASS' : 'FAIL'} · pass=$pass fail=$fail skip=$skip';
}

/// 平台把 JS 返回值多包一层 JSON 编码时的解码（与 `ReaderApi.extractExcerptAtAnchor` 同策略）。
///
/// `evaluateJavascript` / `callAsyncJavaScript` 的返回值在不同实现下可能是
/// Map、JSON 文本、或「JSON 文本再被 JSON 编码一次」的带引号字符串。
dynamic decodeJsPayload(Object? raw) {
  if (raw == null) return null;
  if (raw is Map || raw is List || raw is num || raw is bool) return raw;

  var text = raw.toString().trim();
  if (text.length >= 2 && text.startsWith('"') && text.endsWith('"')) {
    try {
      final once = jsonDecode(text);
      if (once is String) text = once;
    } catch (_) {}
  }
  try {
    return jsonDecode(text);
  } catch (_) {
    return text;
  }
}

Map<String, dynamic> _asMap(Object? v) {
  if (v is Map<String, dynamic>) return v;
  if (v is Map) return v.map((k, val) => MapEntry('$k', val));
  return const {};
}

int _asInt(Object? v, [int fallback = -1]) {
  if (v is int) return v;
  if (v is num) return v.round();
  if (v is String) return int.tryParse(v) ?? fallback;
  return fallback;
}

num _asNum(Object? v, [num fallback = -1]) {
  if (v is num) return v;
  if (v is String) return num.tryParse(v) ?? fallback;
  return fallback;
}

bool _flag(Map<String, dynamic> checks, String key) => checks[key] == true;

/// 把一跑的 payload 变成 6 条判据。
///
/// 期望 payload 形状（JS 侧保证键齐全，缺失即 fail）：
/// ```json
/// {
///   "seq": 1, "url": "...", "mimeHint": "application/xhtml+xml",
///   "checks": {"loaded":true,"styleInjected":true,"eventDelivery":true,
///              "scrollWritable":true,"geometry":true,"reinject":false},
///   "geom": {"innerW":353,"bodyW":353,"clientW":353,"colWidth":353,
///            "safeWidth":353,"scrollWidth":1412,"pageCount":4,"gap":0,
///            "pass":true,"colWidthRaw":"353px","before":0,"after":353},
///   "meta": {"contentType":"...","styleMethod":"style-tag","appendedTo":"head",
///            "elementStyleAvailable":false,"styleCount":3,"textLen":8123},
///   "timings": {"loadMs":183,"gen":1},
///   "hits": {"normal": 2, "custom": 1}
/// }
/// ```
List<ProbeResult> evaluateRun(
  Map<String, dynamic> payload, {
  required int seq,
  required bool hasPrevRun,
}) {
  final checks = _asMap(payload['checks']);
  final geom = _asMap(payload['geom']);
  final meta = _asMap(payload['meta']);
  final timings = _asMap(payload['timings']);
  final hits = _asMap(payload['hits']);

  final results = <ProbeResult>[];
  void add(String id, String name, bool? pass, String detail) {
    results.add(
      ProbeResult(
        seq: seq,
        id: id,
        name: name,
        verdict: pass == null
            ? ProbeVerdict.skip
            : (pass ? ProbeVerdict.pass : ProbeVerdict.fail),
        detail: detail,
      ),
    );
  }

  // ① 文档可读、有内容、真的进过拦截器
  //
  // 不能只看 textLen：封面页/图版页没有正文，只有图片。用 textLen+imgCount 判"有内容"，
  // 但仍要求命中拦截器 —— 否则可能是打开了缓存/空白页。
  final textLen = _asInt(meta['textLen']);
  final imgCount = _asInt(meta['imgCount']);
  final contentScore =
      (textLen > 0 ? textLen : 0) + (imgCount > 0 ? imgCount : 0);
  final norm = _asInt(hits['normal'], 0);
  final custom = _asInt(hits['custom'], 0);
  add(
    '${_prefix(seq)}1',
    '① 章节文档可读 / 有内容',
    _flag(checks, 'loaded') && contentScore > 0 && (norm + custom) > 0,
    'textLen=$textLen imgs=$imgCount content=${meta['contentType'] ?? '?'} '
        '拦截=$norm/$custom',
  );

  // ② 注入的样式真的生效（看计算值，不看"插入成功"）
  add(
    '${_prefix(seq)}2',
    '② 注入样式生效',
    _flag(checks, 'styleInjected'),
    'method=${meta['styleMethod'] ?? '?'} to=${meta['appendedTo'] ?? '?'} '
        'elementStyle=${meta['elementStyleAvailable'] ?? '?'} '
        'outline=${meta['computedOutline'] ?? '?'}',
  );

  // ③ 父页能监听子文档事件
  add(
    '${_prefix(seq)}3',
    '③ 子文档事件可达',
    _flag(checks, 'eventDelivery'),
    'received=${_flag(checks, 'eventDelivery')}',
  );

  // ④ scrollLeft 可写
  //
  // 单页章（封面/标题页）没有可滚距离，判 fail 是测量错误 → 判 SKIP，
  // 滚动能力由多页章作证（Gate 里 skip 会进 notCovered，不会被当成已通过）。
  final before = _asNum(geom['before']);
  final after = _asNum(geom['after']);
  // 只有 JS 明确报了"没有可滚距离"才允许 skip；字段缺失必须 fail（不许 fail-open）
  final hasScrollInfo = geom.containsKey('scrollable');
  final scrollable = geom['scrollable'] == true;
  final maxScroll = _asNum(geom['maxScroll']);
  final scrollOk = _flag(checks, 'scrollWritable')
      ? true
      : ((hasScrollInfo && !scrollable) ? null : false);
  add(
    '${_prefix(seq)}4',
    '④ scrollLeft 可写',
    scrollOk,
    'scroll $before→$after（目标 ${geom['safeWidth'] ?? '?'}，maxScroll=$maxScroll）'
        '${scrollOk == null ? ' · 单页章无可滚距离' : ''}',
  );

  // ⑤ 几何等式
  add(
    '${_prefix(seq)}5',
    '⑤ 几何等式',
    _flag(checks, 'geometry'),
    'innerW/bodyW/clientW/col/safe='
        '${geom['innerW'] ?? '?'}/${geom['bodyW'] ?? '?'}/'
        '${geom['clientW'] ?? '?'}/${geom['colWidth'] ?? '?'}/'
        '${geom['safeWidth'] ?? '?'} scrollWidth=${geom['scrollWidth'] ?? '?'} '
        'pages=${geom['pageCount'] ?? '?'}',
  );

  // ⑥ 重新 src 后重注入仍成立（只对第二跑有意义）
  if (!hasPrevRun) {
    add('${_prefix(seq)}6', '⑥ 重载后重注入', null, '首跑，无前序可比');
  } else {
    final styleCount = _asInt(meta['styleCount']);
    final gen = _asInt(timings['gen'], 0);
    final loadMs = _asInt(timings['loadMs']);
    // 三条同时成立才算：没有重复追加 style、generation 真的前进了、有耗时证据
    final reinject = styleCount == 3 && gen >= 2 && loadMs >= 0;
    add(
      '${_prefix(seq)}6',
      '⑥ 重载后重注入',
      _flag(checks, 'reinject') && reinject,
      'gen=$gen styleCount=$styleCount loadMs=$loadMs',
    );
  }

  return results;
}

String _prefix(int seq) => seq <= 1 ? 'a' : 'b';
