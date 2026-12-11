import 'package:catnap/src/features/reader/presentation/reader_style.dart';
import 'package:catnap/src/web/reader_api.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('颜色解析', () {
    test('6 位 hex 与纸色 / 墨色常量一致', () {
      expect(readerColorFromHex(kReaderPaperHex), kReaderPaperColor);
      expect(readerColorFromHex(kReaderInkHex), kReaderInkColor);
    });

    test('支持 8 位带 alpha 的 hex', () {
      expect(readerColorFromHex('#801A1A1A'), const Color(0x801A1A1A));
    });

    test('非法值退回 fallback', () {
      expect(readerColorFromHex('not-a-color'), kReaderPaperColor);
      expect(
        readerColorFromHex('not-a-color', fallback: Colors.red),
        Colors.red,
      );
    });
  });

  group('主题 payload', () {
    test('日间 / 夜间主题与颜色常量一致', () {
      expect(kReaderLightTheme.surfaceColor, kReaderPaperHex);
      expect(kReaderLightTheme.textColor, kReaderInkHex);
      expect(kReaderNightTheme.surfaceColor, kReaderNightSurfaceHex);
      expect(kReaderNightTheme.textColor, kReaderNightInkHex);
      expect(kReaderNightTheme.fontSize, 18);
    });

    test('是 const，可以在 build 里零成本复用', () {
      const ReaderThemePayload payload = kReaderLightTheme;
      expect(payload.toJson()['surfaceColor'], kReaderPaperHex);
    });
  });

  group('kReaderPaginationCss', () {
    test('分页四行齐全，且 column-gap / 宽高都带 fallback', () {
      // 每个 var() 必须带 fallback：变量缺失时整条声明会被丢弃（不是回退到上一条）。
      expect(
        kReaderPaginationCss,
        contains('column-width: var(--reader-safe-width, 100vw)'),
      );
      expect(
        kReaderPaginationCss,
        contains('column-gap: var(--reader-column-gap'),
      );
      expect(kReaderPaginationCss, contains('column-fill: auto'));
      expect(
        kReaderPaginationCss,
        contains('height: var(--reader-safe-height, 100vh)'),
      );
    });

    test('防御性排版：宽度走白名单（不再通配压宽）、图片不被拆开、滚动条隐藏', () {
      // 旧写法 `body * { max-width: <列宽> }` 会把 div/section 一律压到一页宽，
      // 是「后段文字成团」的根因，已改为白名单 + 百分比。
      expect(kReaderPaginationCss, contains('p, li, dd, dt, blockquote'));
      expect(
        kReaderPaginationCss,
        contains('div, section, article, figure, table, pre'),
      );
      expect(kReaderPaginationCss, contains('max-width: 100% !important'));
      expect(
        kReaderPaginationCss,
        isNot(contains('max-width: var(--reader-safe-width)')),
      );
      expect(kReaderPaginationCss, contains('break-inside: avoid'));
      expect(kReaderPaginationCss, contains('scrollbar-width: none'));
      expect(kReaderPaginationCss, contains('display: none'));
    });

    test('touch-action 落在 body（真滚动容器）上，且配 overscroll-behavior', () {
      // touch-action 不继承：只写在 html 上时 body 的计算值仍是 auto，
      // 横向拖动会被浏览器原生滚动成半页（实测 scrollLeft=1031、列宽 320）。
      // 所以不能只断言「字符串里出现过一次」——必须取 body 规则块再断言。
      final bodyBlock = RegExp(
        r'\nbody \{([\s\S]*?)\n\}',
      ).firstMatch(kReaderPaginationCss)?.group(1);
      expect(bodyBlock, isNotNull, reason: '找不到 body 规则块');
      expect(bodyBlock, contains('touch-action: none'));
      expect(bodyBlock, contains('overscroll-behavior: contain'));
    });

    test('字号 = 基准 × zoom（少了这一个 calc，拖字号正文不会变大）', () {
      expect(
        kReaderPaginationCss,
        contains('calc(var(--reader-font-size, 18px) * var(--reader-zoom, 1))'),
      );
      // html 上的基准也要跟 zoom 走，rem 单位才不会「不跟着放大」
      expect(
        kReaderPaginationCss,
        contains('calc(16px * var(--reader-zoom, 1))'),
      );
    });

    test('总装 CSS 同时包含普通样式和分页样式，且分页在后面', () {
      expect(kReaderAllCss, contains(kReaderCss));
      expect(kReaderAllCss, contains(kReaderPaginationCss));
      expect(
        kReaderAllCss.indexOf('column-fill: auto'),
        greaterThan(kReaderAllCss.indexOf('text-indent: 2em')),
      );
    });
  });

  group('injectReaderStyle', () {
    test('额外脚本注入到 </head> 之前，且只有一份 viewport', () {
      const xhtml = '<html><head><title>x</title></head><body>hi</body></html>';

      final html = injectReaderStyle(
        xhtml,
        extraHead: '<script>/*controller*/</script>',
      );

      expect(html, contains('<script>/*controller*/</script>'));
      expect(html, contains('id="$kReaderStyleTagId"'));
      expect(html, contains('name="viewport"'));
      expect(RegExp('name="viewport"').allMatches(html).length, 1);
      // 注入点必须在 </head> 之前，否则部分内核不认
      expect(html.indexOf('/*controller*/'), lessThan(html.indexOf('</head>')));
    });

    test('书里已有 viewport 时不重复插入', () {
      const xhtml =
          '<html><head>'
          '<meta name="viewport" content="width=device-width" />'
          '</head><body>x</body></html>';

      final html = injectReaderStyle(xhtml);

      expect(RegExp('name="viewport"').allMatches(html).length, 1);
    });

    test('没有 head 时补一个最小外壳', () {
      const xhtml = '<body><p>hi</p></body>';

      final html = injectReaderStyle(xhtml, extraHead: '<script>x</script>');

      expect(html, contains('<head>'));
      expect(html, contains('<script>x</script>'));
      expect(html, contains('<body><p>hi</p></body>'));
    });

    test('RTL 书会追加 direction: rtl', () {
      const xhtml = '<html><head></head><body>x</body></html>';

      final html = injectReaderStyle(xhtml, rightToLeft: true);

      expect(html, contains('body { direction: rtl; }'));
    });
  });
}
