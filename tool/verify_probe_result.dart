// 探针判定的纯 Dart 验证（替代不可用的 flutter test）。
//
//   dart run tool/verify_probe_result.dart
//
// 守两件事：
// 1. `decodeJsPayload` 能处理平台多包一层引号的三种形态；
// 2. 判定逻辑"宁可 fail 不误判 pass"——缺字段、空正文、未进拦截器都不许算通过。

import 'package:catnap/src/features/reader/presentation/debug/probe_result.dart';

int _passed = 0;

void check(bool condition, String name) {
  if (!condition) {
    throw StateError('FAIL: $name');
  }
  _passed++;
}

Map<String, dynamic> payload({
  int seq = 1,
  bool loaded = true,
  bool styleInjected = true,
  bool eventDelivery = true,
  bool scrollWritable = true,
  bool geometry = true,
  bool reinject = false,
  bool scrollable = true,
  int maxScroll = 3240,
  int textLen = 8123,
  int hitsNormal = 2,
  int hitsCustom = 1,
  int styleCount = 3,
  int gen = 1,
  int loadMs = 183,
}) => {
  'seq': seq,
  'url': 'epub://localhost/book/HASH/OEBPS/ch1.xhtml?probe=$seq',
  'mimeHint': 'application/xhtml+xml',
  'checks': {
    'loaded': loaded,
    'styleInjected': styleInjected,
    'eventDelivery': eventDelivery,
    'scrollWritable': scrollWritable,
    'geometry': geometry,
    'reinject': reinject,
  },
  'geom': {
    'innerW': 353,
    'bodyW': 353,
    'clientW': 353,
    'colWidth': 353,
    'safeWidth': 353,
    'scrollWidth': 1412,
    'pageCount': 4,
    'gap': 0,
    'pass': true,
    'colWidthRaw': '353px',
    'before': 0,
    'after': 353,
    'scrollable': scrollable,
    'maxScroll': maxScroll,
  },
  'meta': {
    'contentType': 'application/xhtml+xml',
    'styleMethod': 'style-tag',
    'appendedTo': 'head',
    'elementStyleAvailable': false,
    'styleCount': styleCount,
    'textLen': textLen,
    'computedOutline': '3px',
  },
  'timings': {'loadMs': loadMs, 'gen': gen},
  'hits': {'normal': hitsNormal, 'custom': hitsCustom},
};

void main() {
  // ① decodeJsPayload：4 种输入
  check(
    decodeJsPayload('{"a":1}') is Map,
    'decode：裸 JSON 文本 → Map',
  );
  check(
    (decodeJsPayload('"{\\"a\\":1}"') as Map)['a'] == 1,
    'decode：多包一层引号 → Map',
  );
  check(decodeJsPayload({'a': 1}) is Map, 'decode：Map 原样返回');
  check(decodeJsPayload(null) == null, 'decode：null 原样返回');
  check(decodeJsPayload('not-json') == 'not-json', 'decode：非 JSON 文本原样返回');

  // ② 首跑：a1..a5 通过，a6 skip
  final run1 = evaluateRun(payload(), seq: 1, hasPrevRun: false);
  check(run1.length == 6, '首跑产生 6 条判据');
  check(run1.take(5).every((r) => r.isPass), '首跑 ①–⑤ 全 pass');
  check(run1.last.isSkip, '首跑 ⑥ 是 skip（无前序）');

  // ③ 第二跑：⑥ 的三条前置条件
  final run2 = evaluateRun(
    payload(seq: 2, reinject: true, styleCount: 3, gen: 2, loadMs: 187),
    seq: 2,
    hasPrevRun: true,
  );
  check(run2.last.isPass, '⑥：styleCount=3 且 gen=2 且 loadMs≥0 → pass');

  final dupStyle = evaluateRun(
    payload(seq: 2, reinject: true, styleCount: 4, gen: 2),
    seq: 2,
    hasPrevRun: true,
  );
  check(dupStyle.last.isFail, '⑥：style 重复追加（4 条）→ fail');

  final sameGen = evaluateRun(
    payload(seq: 2, reinject: true, gen: 1),
    seq: 2,
    hasPrevRun: true,
  );
  check(sameGen.last.isFail, '⑥：generation 没前进 → fail');

  // JS 说 pass 但 Dart 侧证据不足，也不能放过
  final jsSaysPassButDup = evaluateRun(
    payload(seq: 2, reinject: true, styleCount: 5),
    seq: 2,
    hasPrevRun: true,
  );
  check(jsSaysPassButDup.last.isFail, '⑥：JS 与本地证据冲突时取 fail');

  // ④ 缺字段 → fail（不得当 pass）
  final empty = evaluateRun(const {}, seq: 1, hasPrevRun: false);
  check(empty.length == 6, '空 payload 仍产出 6 条');
  check(empty.take(5).every((r) => r.isFail), '空 payload ①–⑤ 全 fail');
  check(
    empty.first.detail.contains('textLen=-1'),
    '空 payload 的 detail 写明缺失（textLen=-1）',
  );

  // ⑤ 正文为空 / 未进拦截器 → ① fail
  final noText = evaluateRun(payload(textLen: 0), seq: 1, hasPrevRun: false);
  check(noText.first.isFail, '①：textLen=0 → fail');

  final noHits = evaluateRun(
    payload(hitsNormal: 0, hitsCustom: 0),
    seq: 1,
    hasPrevRun: false,
  );
  check(noHits.first.isFail, '①：拦截命中 0 → fail（打开的是空白/缓存）');

  // ⑥ 样式注入未生效 → ② fail（即使 style 元素插进去了）
  final styleNoEffect = evaluateRun(
    payload(styleInjected: false),
    seq: 1,
    hasPrevRun: false,
  );
  check(styleNoEffect[1].isFail, '②：计算值没变 → fail');

  // ⑦ 单页章（无 maxScroll）→ ④ 判 SKIP，不是 fail
  final singlePage = evaluateRun(
    payload(scrollWritable: false, scrollable: false, maxScroll: 0),
    seq: 2,
    hasPrevRun: true,
  );
  check(singlePage[3].isSkip, '④：单页章无可滚距离 → skip（不算失败）');
  check(
    singlePage[3].detail.contains('单页章'),
    '④：skip 的 detail 写明原因',
  );

  // 可滚但 scrollLeft 没变 → 真失败（scrolling="no" 锁死的情形）
  final lockedScroll = evaluateRun(
    payload(scrollWritable: false, scrollable: true, maxScroll: 3240),
    seq: 1,
    hasPrevRun: false,
  );
  check(lockedScroll[3].isFail, '④：有可滚距离但写不进去 → fail');

  // ⑧ Gate 汇总
  final gateAll = ProbeGate.compute(run1);
  check(gateAll.pass == 5 && gateAll.fail == 0 && gateAll.skip == 1, 'Gate 计数：5/0/1');
  check(gateAll.ok, 'Gate：0 fail 即 ok（skip 不算 fail）');
  check(gateAll.notCovered.length == 1, 'Gate：skip 必须进 notCovered');

  final gateFail = ProbeGate.compute(run2.take(5).toList().sublist(0, 4)
    ..add(
      const ProbeResult(
        seq: 2,
        id: 'b5',
        name: '⑤ 几何等式',
        verdict: ProbeVerdict.fail,
        detail: 'colWidth=auto',
      ),
    ));
  check(gateFail.fail == 1 && !gateFail.ok, 'Gate：有 fail 即 not ok');

  // ⑧ id 前缀按 seq 生成，两跑不串号
  check(run1.first.id == 'a1' && run1.last.id == 'a6', 'seq=1 用 a 前缀');
  check(run2.first.id == 'b1' && run2.last.id == 'b6', 'seq=2 用 b 前缀');

  // ignore: avoid_print
  print('verify_probe_result: $_passed 项通过');
}
