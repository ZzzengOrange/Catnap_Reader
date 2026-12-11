import 'package:catnap/src/web/reader_api.dart';
import 'package:catnap/src/web/webview_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

/// ReaderApi 的「代码注入」加固测试。
void main() {
  /// 造一个「只捕获 JS、不真的执行」的桥。
  ({WebViewBridge bridge, ReaderApi api, String? Function() source}) harness({
    bool resolveToken = true,
  }) {
    final bridge = WebViewBridge();
    String? captured;
    bridge.debugEvaluateOverride = (js) async {
      captured = js;
      if (resolveToken) bridge.resolveToken(1);
    };
    return (bridge: bridge, api: ReaderApi(bridge), source: () => captured);
  }

  group('字符串参数', () {
    test('ping 用 jsonEncode 处理引号、反斜杠和换行', () async {
      final h = harness();
      const tricky = 'say "hi" \\ and \n newline';

      await h.api.ping(tricky);

      final source = h.source();
      expect(source, isNotNull);
      expect(source, startsWith('window.readerApi.ping(1, '));
      // jsonEncode 的结果：所有 " 和 \ 都被转义，换行变成 \n 两个字符
      expect(source, contains(r'"say \"hi\" \\ and \n newline"'));
      // 不能退化成单引号包裹的裸插值
      expect(source, isNot(contains("ping(1, 'say")));
    });

    test('updateTheme 的 payload 是合法 JSON 对象字面量', () async {
      final h = harness();

      await h.api.updateTheme(
        const ReaderThemePayload(
          surfaceColor: '#FBF8F3',
          textColor: '#2B2B2B',
          fontSize: 18,
          safeWidth: 360,
          safeHeight: 640,
          padTop: 24,
          padLeft: 20,
        ),
      );

      final source = h.source()!;
      expect(source, contains('"surfaceColor":"#FBF8F3"'));
      expect(source, contains('"textColor":"#2B2B2B"'));
      expect(source, contains('"fontSize":18.0'));
      // 分页尺寸必须一起下发，JS 才能算页数
      expect(source, contains('"safeWidth":360.0'));
      expect(source, contains('"safeHeight":640.0'));
      expect(source, contains('"padTop":24.0'));
      expect(source, contains('"padLeft":20.0'));
      // 分页模式下 gap 固定为 0（pageStep == safeWidth），见 kColumnGap
      expect(source, contains('"columnGap":0'));
      expect(source, startsWith('window.readerApi.updateTheme(1, {'));
      expect(source, endsWith('})'));
    });
  });

  group('数字参数', () {
    test('jumpToPage 的页码是合法数字字面量', () async {
      final h = harness();

      await h.api.jumpToPage(5);

      expect(h.source(), 'window.readerApi.jumpToPage(1, 5)');
    });

    test('NaN / Infinity 被替换成 0，不会让 jsonEncode 抛异常', () async {
      final h = harness(resolveToken: false);

      await h.api.checkTapElementAt(double.nan, double.infinity);

      expect(h.source(), 'window.readerApi.checkTapElementAt(0, 0)');
    });

    test('restoreScrollPosition 把比例夹到 0..1', () async {
      final h = harness();

      await h.api.restoreScrollPosition(2.5);

      expect(h.source(), 'window.readerApi.restoreScrollPosition(1, 1.0)');
    });

    test('setAnchors 用 jsonEncode 传数组，不分配 token', () async {
      final bridge = WebViewBridge();
      String? captured;
      bridge.debugEvaluateOverride = (js) async {
        captured = js;
      };
      final api = ReaderApi(bridge);

      await api.setAnchors(['top', 's1"x']);

      expect(captured, 'window.readerApi.setAnchors(["top","s1\\"x"])');
      expect(bridge.issuedCount, 0);
    });

    test('scrollToAnchor 的锚点经过 jsonEncode', () async {
      final h = harness();

      await h.api.scrollToAnchor('sec 1"');

      expect(h.source(), 'window.readerApi.scrollToAnchor(1, "sec 1\\"")');
    });

    test('debugPagination 不分配 token', () async {
      final bridge = WebViewBridge();
      String? captured;
      bridge.debugEvaluateOverride = (js) async {
        captured = js;
      };
      final api = ReaderApi(bridge);

      await api.debugPagination();

      expect(captured, 'window.readerApi.debugPagination()');
      expect(bridge.issuedCount, 0);
    });

    test('debugInteraction 不分配 token（第 12 章）', () async {
      final bridge = WebViewBridge();
      String? captured;
      bridge.debugEvaluateOverride = (js) async {
        captured = js;
      };
      final api = ReaderApi(bridge);

      await api.debugInteraction();

      expect(captured, 'window.readerApi.debugInteraction()');
      expect(bridge.issuedCount, 0);
    });
  });

  group('ReaderThemePayload', () {
    test('toJson 字段名与 JS 侧一致', () {
      const payload = ReaderThemePayload(
        surfaceColor: '#000000',
        textColor: '#FFFFFF',
        fontSize: 20,
      );

      expect(payload.toJson(), {
        'surfaceColor': '#000000',
        'textColor': '#FFFFFF',
        'fontSize': 20.0,
        'zoom': 1.0,
        'safeWidth': 0.0,
        'safeHeight': 0.0,
        'padTop': 0.0,
        'padLeft': 0.0,
        'columnGap': 0,
        // 排版细节也必须一起下发
        'lineHeight': 1.8,
        'paragraphSpacing': 0.9,
        'textIndent': 2.0,
        'textAlign': 'justify',
        'fontFamily': '',
      });
    });

    test('copyWith 只改指定字段，并保留分页尺寸', () {
      const payload = ReaderThemePayload(
        surfaceColor: '#000000',
        textColor: '#FFFFFF',
        fontSize: 18,
        safeWidth: 360,
        safeHeight: 640,
      );

      final bigger = payload.copyWith(fontSize: 22);
      expect(bigger.surfaceColor, payload.surfaceColor);
      expect(bigger.textColor, payload.textColor);
      expect(bigger.fontSize, 22);
      expect(bigger.safeWidth, 360);
      expect(bigger.safeHeight, 640);
      expect(bigger.columnGap, kColumnGap);
    });

    test('copyWith 能单独放大 zoom，不动基准字号', () {
      const payload = ReaderThemePayload(
        surfaceColor: '#FBF8F3',
        textColor: '#2B2B2B',
        fontSize: 18,
      );

      final bigger = payload.copyWith(zoom: 1.5);
      expect(bigger.zoom, 1.5);
      expect(bigger.fontSize, 18);
      expect(bigger.toJson()['zoom'], 1.5);
    });
  });
}
