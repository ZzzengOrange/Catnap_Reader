import 'package:flutter/foundation.dart';

/// 渲染层选择开关。
///
/// 优先级（高 → 低）：
/// 1. 单书覆盖（Stage 3 接入，存 prefs）
/// 2. 运行期开关 [useFramed]（设置面板 / 调试面板改写）
/// 3. 编译期默认值 [framedByDefault]
///
/// 用途：让新旧两套渲染层在同一份代码里共存，出问题可即时回退，
/// 也是 Stage 1–4 期间做同机 A/B 对比的入口。
class ReaderRendererMode {
  ReaderRendererMode._();

  /// 编译期默认：Stage 5A（2026-12-07）起**默认启用** iframe 渲染层。
  ///
  /// 仍保留 `--dart-define=CATNAP_FRAME_RENDERER=false` 作为构建期回退；
  /// 运行期回退走设置页「渲染」开关（[useFramed]）。
  static const bool framedByDefault = bool.fromEnvironment(
    'CATNAP_FRAME_RENDERER',
    defaultValue: true,
  );

  /// 运行期开关。Stage 1–2 恒等于编译期默认值；Stage 3 起由调试面板改写。
  static final ValueNotifier<bool> useFramed = ValueNotifier<bool>(
    framedByDefault,
  );

  /// 这些书强制走旧渲染层。
  ///
  /// 目前只有 RTL（`page-progression-direction="rtl"`）：竖排/日漫的
  /// `scrollLeft` 语义与 `pageStep` 相反，iframe 链路尚未适配（见计划 RTL 风险项）。
  /// Stage RTL 实验开关：开启后 RTL 书也走新链路（方案 B 验收用）。
  /// 默认关——合成书验收通过前，RTL 继续走旧层。
  static const bool rtlNewPipeline = bool.fromEnvironment(
    'CATNAP_RTL_NEW',
    defaultValue: false,
  );

  static bool forceLegacyFor({required bool isRtl}) =>
      isRtl && !rtlNewPipeline;

  /// 给定一本书，最终使用哪套渲染层。
  static bool resolveFor({required bool isRtl}) {
    if (forceLegacyFor(isRtl: isRtl)) return false;
    return useFramed.value;
  }

  /// 调试用：强制切回旧渲染层并记录原因。
  @visibleForTesting
  static void forceLegacy() {
    useFramed.value = false;
  }
}
