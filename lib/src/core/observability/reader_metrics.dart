/// 阅读会话指标：只做计数与聚合，不依赖 Flutter，便于纯 Dart 校验。
///
/// 设计目的（P0-3/P0-4）：
/// - 现在各项指标散落在 `debugPrint` 里，灰度期无法汇总，排查只能靠翻 logcat；
/// - 这里给出**唯一出口**：一次会话结束时输出一行 `[frame] metrics ...`，
///   包含首屏、章切换 P50、资源门超时、降级次数、桥超时。
/// - 纯 Dart（不 import flutter），因此 `dart run tool/verify_reader_metrics.dart`
///   就能在无设备、无 flutter_tester 的环境里校验聚合逻辑。
class ReaderMetrics {
  int _firstScreenMs = 0;
  final List<int> _switchMs = <int>[];
  int _gateTimeouts = 0;
  int _gateMaxMs = 0;
  int _degradedCount = 0;
  String _lastDegradedReason = '';
  int _bridgeIssued = 0;
  int _bridgeTimeouts = 0;

  int get firstScreenMs => _firstScreenMs;
  int get switchCount => _switchMs.length;
  int get gateTimeouts => _gateTimeouts;
  int get gateMaxMs => _gateMaxMs;
  int get degradedCount => _degradedCount;
  String get lastDegradedReason => _lastDegradedReason;
  int get bridgeIssued => _bridgeIssued;
  int get bridgeTimeouts => _bridgeTimeouts;

  /// 首屏只记第一次（后续重排/换章的就绪不算首屏）。
  void markFirstScreen(int ms) {
    if (_firstScreenMs == 0 && ms > 0) _firstScreenMs = ms;
  }

  /// 章切换耗时：只保留有效值，避免 0 或负数污染中位数。
  void recordSwitch(int ms) {
    if (ms > 0) _switchMs.add(ms);
  }

  /// 资源门回执：`reason` 为 JS 侧返回的 `ready` / `timeout` / `empty`。
  void recordGate(String reason, int ms) {
    if (reason == 'timeout') _gateTimeouts++;
    if (ms > _gateMaxMs) _gateMaxMs = ms;
  }

  void recordDegraded(String reason) {
    _degradedCount++;
    _lastDegradedReason = reason;
  }

  void recordBridge({required int issued, required int timeouts}) {
    _bridgeIssued = issued;
    _bridgeTimeouts = timeouts;
  }

  /// 中位数（偶数取中间偏下，和项目里其他 P50 口径一致）。
  int get switchP50 {
    if (_switchMs.isEmpty) return 0;
    final sorted = List<int>.of(_switchMs)..sort();
    return sorted[(sorted.length - 1) ~/ 2];
  }

  /// 一行汇总，字段顺序固定，便于日志检索与后续采集。
  String summary() {
    final p50 = switchP50;
    return '[frame] metrics first=${_firstScreenMs}ms '
        'switch_p50=${p50}ms switch_n=$switchCount '
        'gate_timeout=$_gateTimeouts gate_max=${_gateMaxMs}ms '
        'degraded=$_degradedCount bridge_issued=$_bridgeIssued '
        'bridge_timeout=$_bridgeTimeouts';
  }

  /// 降级原因单独一行，避免 summary 过长。
  String degradedLine() =>
      _lastDegradedReason.isEmpty ? '' : '[frame] degraded_reason=$_lastDegradedReason';
}
