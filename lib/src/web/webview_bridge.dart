import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

/// 管理 JS ↔ Dart 之间的通信（基于 [InAppWebViewController]）。
class WebViewBridge {
  /// 当前绑定的 WebView 控制器。
  InAppWebViewController? _controller;

  /// 测试用：替换真实的 `evaluateJavascript`。
  @visibleForTesting
  Future<void> Function(String source)? debugEvaluateOverride;

  /// 测试用：替换真实的 `evaluateJavascript`（需要返回值的那些调用）。
  @visibleForTesting
  Future<Object?> Function(String source)? debugEvaluateResultOverride;

  /// 递增的 token 计数器。
  int _currentToken = 0;

  /// token → 等待它的 Completer。
  final Map<int, Completer<void>> _completers = {};

  // 调试统计（不是必须的，但排查「token 永远超时」时很香）
  int _issuedCount = 0;
  int _timeoutCount = 0;

  /// 累计发出过多少个 token
  int get issuedCount => _issuedCount;

  /// 当前还挂着、没人回的 token 数
  int get pendingCount => _completers.length;

  /// 累计超时次数
  int get timeoutCount => _timeoutCount;

  /// 一行调试摘要：排查「token 不回」时直接打进日志，不用接面板。
  String get stats =>
      'issued=$_issuedCount timeout=$_timeoutCount pending=${_completers.length}';

  /// 是否已经绑定控制器
  bool get isAttached => _controller != null;

  // 控制器生命周期

  /// 绑定一个活的 [InAppWebViewController]。
  void attach(InAppWebViewController controller) {
    final previous = _controller;
    if (previous != null && !identical(previous, controller)) {
      _failPending(StateError('WebViewBridge: 控制器已被替换'));
    }
    _controller = controller;
    debugPrint('WebViewBridge: 已绑定控制器');
  }

  /// 解绑，并让所有还在等待的 Completer 立刻以错误结束。
  void detach() {
    _controller = null;
    _failPending(StateError('WebViewBridge detached'));
    debugPrint('WebViewBridge: 已解绑（累计发出 $_issuedCount，超时 $_timeoutCount）');
  }

  /// 把所有挂起的 Completer 以 [error] 结束，并清空等待表。
  void _failPending(Object error) {
    if (_completers.isEmpty) return;
    final pending = _completers.values.toList(growable: false);
    _completers.clear();
    for (final completer in pending) {
      if (!completer.isCompleted) {
        completer.completeError(error);
      }
    }
  }

  // 执行 JS

  /// 在 WebView 里执行 [source]。
  Future<void> evaluate(String source) async {
    final override = debugEvaluateOverride;
    if (override != null) {
      await override(source);
      return;
    }

    final controller = _controller;
    if (controller == null) {
      debugPrint('WebViewBridge: controller 未就绪，跳过 JS: $source');
      return;
    }
    try {
      await controller.evaluateJavascript(source: source);
    } catch (e) {
      // JS 里的运行时错误通常不会抛到这里（只会返回 null / 打 console），能抛上来的多是平台通道问题。
      debugPrint('WebViewBridge: 执行 JS 失败：$e\n$source');
    }
  }

  /// 在 WebView 里执行 [source] 并取回返回值。
  Future<Object?> evaluateResult(String source) async {
    final override = debugEvaluateResultOverride;
    if (override != null) return override(source);

    final controller = _controller;
    if (controller == null) {
      debugPrint('WebViewBridge: controller 未就绪，跳过 JS 取值: $source');
      return null;
    }
    try {
      return await controller.evaluateJavascript(source: source);
    } catch (e) {
      debugPrint('WebViewBridge: 执行 JS（取值）失败：$e\n$source');
      return null;
    }
  }

  // token 管理

  /// 分配一个新 token 并登记一个 [Completer]。
  int issueToken() {
    _currentToken++;
    _issuedCount++;
    final completer = Completer<void>();
    // 有些 token 是「先发出去、过一会儿才 wait」的（call 的用法）。
    completer.future.ignore();
    _completers[_currentToken] = completer;
    return _currentToken;
  }

  /// 由 `onEventFinished` 的 JS handler 调用，解开一个挂起的 token。
  void resolveToken(int token) {
    if (token == -1) return;

    // 用 remove 而不是 [token]：顺手清理，避免 Map 无限增长。
    final completer = _completers.remove(token);
    if (completer == null) {
      // 两种情况：① 已经超时被移除（正常，debug 级别就够）；
      debugPrint('WebViewBridge: 没有 token $token 对应的 Completer');
      return;
    }
    if (!completer.isCompleted) {
      completer.complete();
    }
  }

  // 等待

  /// 等 [token] 被解开，或者 [timeoutMs] 毫秒后超时。
  Future<void> waitForEvent(int token, [int timeoutMs = 10000]) async {
    final completer = _completers[token];
    if (completer == null) {
      // -1 哨兵走这里（本来就没有登记）；
      debugPrint('WebViewBridge: token $token 没有 Completer（可能已超时）');
      return;
    }
    return completer.future.timeout(
      Duration(milliseconds: timeoutMs),
      onTimeout: () {
        _timeoutCount++;
        _completers.remove(token);
        debugPrint(
          'WebViewBridge: token $token 在 ${timeoutMs}ms 后超时'
          '（累计 $_timeoutCount 次，挂起 ${_completers.length}）',
        );
      },
    );
  }

  Future<void> waitForEvents(List<int> tokens, [int timeoutMs = 10000]) async {
    await Future.wait(tokens.map((t) => waitForEvent(t, timeoutMs)));
  }

  // 便捷封装

  /// 分配 token → 执行 [source] 生成的 JS → 返回 token（不等）。
  Future<int> call(String Function(int token) source) async {
    if (_controller == null && debugEvaluateOverride == null) {
      debugPrint('WebViewBridge: controller 未就绪，跳过调用');
      return -1;
    }
    final token = issueToken();
    await evaluate(source(token));
    return token;
  }

  /// 分配 token → 执行 JS → 立刻等它完成（默认 10 秒超时）。
  Future<void> callAndWait(
    String Function(int token) source, [
    int timeoutMs = 10000,
  ]) async {
    final token = await call(source);
    await waitForEvent(token, timeoutMs);
  }
}
