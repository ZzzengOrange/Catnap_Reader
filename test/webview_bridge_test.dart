import 'package:catnap/src/web/webview_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

/// WebViewBridge 的 token / Completer 语义测试。
void main() {
  group('token 分配与解析', () {
    test('issueToken 从 1 开始递增，并登记挂起数', () {
      final bridge = WebViewBridge();

      expect(bridge.issueToken(), 1);
      expect(bridge.issueToken(), 2);
      expect(bridge.issueToken(), 3);

      expect(bridge.issuedCount, 3);
      expect(bridge.pendingCount, 3);
    });

    test('resolveToken 用 remove 清理，重复解析不会抛异常', () {
      final bridge = WebViewBridge();
      final token = bridge.issueToken();

      bridge.resolveToken(token);
      expect(bridge.pendingCount, 0);

      // 第二次解析应该只打日志，不抛 StateError
      bridge.resolveToken(token);
      expect(bridge.pendingCount, 0);
    });

    test('-1 是哨兵：直接忽略，不查表也不破坏已有挂起项', () {
      final bridge = WebViewBridge();
      final token = bridge.issueToken();

      bridge.resolveToken(-1);

      expect(bridge.pendingCount, 1, reason: '哨兵不该清掉真实 token');
      expect(bridge.timeoutCount, 0);

      bridge.resolveToken(token);
      expect(bridge.pendingCount, 0);
    });
  });

  group('等待与超时', () {
    test('resolveToken 后 waitForEvent 正常返回', () async {
      final bridge = WebViewBridge();
      final token = bridge.issueToken();

      final waiting = bridge.waitForEvent(token, 1000);
      bridge.resolveToken(token);

      await waiting;
      expect(bridge.pendingCount, 0);
    });

    test('超时只打日志、不抛异常，并清理挂起项', () async {
      final bridge = WebViewBridge();
      final token = bridge.issueToken();

      // 没人回 token：应该安静地超时返回，而不是抛异常
      await bridge.waitForEvent(token, 20);

      expect(bridge.timeoutCount, 1);
      expect(bridge.pendingCount, 0);
    });

    test('waitForEvents 并发等待一组 token', () async {
      final bridge = WebViewBridge();
      final a = bridge.issueToken();
      final b = bridge.issueToken();

      final waiting = bridge.waitForEvents([a, b], 1000);
      Future<void>.delayed(const Duration(milliseconds: 10), () {
        bridge.resolveToken(a);
        bridge.resolveToken(b);
      });

      await waiting;
      expect(bridge.pendingCount, 0);
      expect(bridge.timeoutCount, 0);
    });

    test('detach 让所有挂起的等待以 StateError 结束', () async {
      final bridge = WebViewBridge();
      final token = bridge.issueToken();
      final waiting = bridge.waitForEvent(token, 5000);

      bridge.detach();

      await expectLater(waiting, throwsA(isA<StateError>()));
      expect(bridge.pendingCount, 0);
      expect(bridge.isAttached, isFalse);
    });
  });

  group('无控制器时的降级', () {
    test('call 返回 -1，waitForEvent(-1) 立即返回', () async {
      final bridge = WebViewBridge();

      final token = await bridge.call(
        (t) => 'window.readerApi.ping($t, "no controller")',
      );

      expect(token, -1);
      await bridge.waitForEvent(token, 10);

      expect(bridge.issuedCount, 0);
      expect(bridge.timeoutCount, 0);
      expect(bridge.pendingCount, 0);
    });
  });
}
