// 阅读会话指标的纯 Dart 校验（不需要 flutter_tester、不需要设备）。
//
//   dart run tool/verify_reader_metrics.dart
//
// 守三件事：
// 1. P50 口径（偶数取中间偏下）与项目其他统计一致；
// 2. 资源门只有 reason=timeout 才计数，ready 不计；
// 3. summary 字段顺序固定，便于日志采集。

import 'package:catnap/src/core/observability/reader_metrics.dart';

int _passed = 0;

void check(bool condition, String name) {
  if (!condition) throw StateError('FAIL: $name');
  _passed++;
}

void main() {
  // ① 首屏只记第一次
  final m = ReaderMetrics();
  m.markFirstScreen(420);
  m.markFirstScreen(900);
  check(m.firstScreenMs == 420, '首屏只记第一次');

  // ② P50：奇数取中；偶数取中间偏下
  m.recordSwitch(100);
  m.recordSwitch(80);
  m.recordSwitch(120);
  check(m.switchP50 == 100, '奇数个 P50 取中位');
  m.recordSwitch(200);
  check(m.switchP50 == 100, '偶数个 P50 取中间偏下');
  check(m.switchCount == 4, '切换次数统计');

  // ③ 资源门：ready 不计超时，timeout 计；max 取最大
  m.recordGate('ready', 19);
  m.recordGate('ready', 48);
  check(m.gateTimeouts == 0, 'ready 不计超时');
  check(m.gateMaxMs == 48, 'gate_max 取最大值');
  m.recordGate('timeout', 1200);
  check(m.gateTimeouts == 1, 'timeout 计数');

  // ④ 降级与桥计数
  m.recordDegraded('重排已达上限（2 次）');
  m.recordDegraded('几何自检失败');
  check(m.degradedCount == 2, '降级次数');
  check(m.lastDegradedReason == '几何自检失败', '保留最后一次降级原因');
  m.recordBridge(issued: 13, timeouts: 0);
  check(m.bridgeIssued == 13 && m.bridgeTimeouts == 0, '桥计数写入');

  // ⑤ summary 字段顺序固定
  final s = m.summary();
  const expectedOrder = [
    'first=420ms',
    'switch_p50=100ms',
    'switch_n=4',
    'gate_timeout=1',
    'gate_max=1200ms',
    'degraded=2',
    'bridge_issued=13',
    'bridge_timeout=0',
  ];
  var cursor = 0;
  for (final token in expectedOrder) {
    final at = s.indexOf(token);
    check(at >= cursor, 'summary 字段顺序：$token');
    cursor = at;
  }
  check(m.degradedLine().contains('几何自检失败'), '降级原因单独一行');

  // ⑥ 空会话不崩、不产生假数据
  final empty = ReaderMetrics();
  check(empty.switchP50 == 0, '空会话 P50 为 0');
  check(empty.summary().contains('first=0ms'), '空会话首屏为 0');
  check(empty.degradedLine().isEmpty, '无降级时输出空串');

  // ignore: avoid_print
  print('verify_reader_metrics: $_passed 项通过');
}
