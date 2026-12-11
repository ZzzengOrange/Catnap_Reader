import 'package:catnap/src/web/reader_script.dart';
import 'package:flutter_test/flutter_test.dart';

/// 注入脚本的「契约测试」。
void main() {
  const uplinkNames = [
    'onPageCountReady',
    'onPageChanged',
    'onScrollAnchors',
    'onTap',
    'onFootnoteTap',
    'onLinkTap',
    'onImageLongPress',
    'onViewportResize',
    'onSwipe',
    'onEventFinished',
  ];

  test('FlutterBridge 含 10 个上行事件名', () {
    for (final name in uplinkNames) {
      expect(
        kReaderControllerJs,
        contains("'$name'"),
        reason: '控制器里缺少上行事件 $name',
      );
    }
  });

  test('脚本不含会截断 <script> 标签的字符串', () {
    expect(kReaderControllerJs, isNot(contains('</script>')));
  });

  test('分页三个纯函数存在，且没有 currentPage 缓存', () {
    expect(kReaderControllerJs, contains('function calculatePageCount'));
    expect(kReaderControllerJs, contains('function calculateScrollOffset'));
    expect(kReaderControllerJs, contains('function calculateCurrentPageIndex'));
    expect(kReaderControllerJs, contains('function pageStep'));

    // 页码必须是 scrollLeft 的纯函数：一旦缓存就会和真实滚动不同步
    expect(
      RegExp(r'\b(?:var|let)\s+currentPage\b').hasMatch(kReaderControllerJs),
      isFalse,
      reason: 'JS 里不应该缓存 currentPage',
    );
  });

  test('滚动/翻页的硬约束存在', () {
    expect(kReaderControllerJs, contains("behavior: 'auto'"));
    expect(kReaderControllerJs, contains('body.scrollTo'));
    expect(
      kReaderControllerJs,
      contains('Math.min(Math.round(target), count - 1)'),
    );
    expect(kReaderControllerJs, contains("addEventListener('scroll'"));
  });

  test('目录锚点监测与锚点跳转存在', () {
    expect(kReaderControllerJs, contains('currentAnchors'));
    expect(kReaderControllerJs, contains('function detectActiveAnchor'));
    expect(kReaderControllerJs, contains('threshold = 50'));
    expect(kReaderControllerJs, contains('setAnchors: function'));
    expect(kReaderControllerJs, contains('scrollToAnchor: function'));
  });

  test('字号缩放走 CSS 变量，不写内联 fontSize', () {
    expect(kReaderControllerJs, contains("'--reader-zoom'"));
    expect(kReaderControllerJs, contains("'--reader-font-size'"));
    // 内联 fontSize 会把 calc(基准 × 倍数) 覆盖成固定值 —— 症状是「重新分页了，但字没变大」。
    expect(kReaderControllerJs, isNot(contains('body.style.fontSize')));
  });

  test('脚注索引：四叉树 + 六种形态 + 优先级', () {
    // 四叉树本体
    expect(kReaderControllerJs, contains('function QuadTree'));
    expect(kReaderControllerJs, contains('QuadTree.prototype.insert'));
    expect(kReaderControllerJs, contains('QuadTree.prototype.query'));
    expect(kReaderControllerJs, contains('function rectIntersects'));

    // 六种形态的选择器
    expect(kReaderControllerJs, contains("'img, image'"));
    expect(kReaderControllerJs, contains("querySelectorAll('a')"));
    expect(kReaderControllerJs, contains("hasAttr(img, 'zy-footnote')"));
    expect(kReaderControllerJs, contains("hasClass(img, 'duokan-footnote')"));
    expect(kReaderControllerJs, contains("closest('note')"));
    expect(kReaderControllerJs, contains('epubType === \'noteref\''));
    expect(kReaderControllerJs, contains("'span.notes, .notes'"));

    // 优先级：img=2 / a=3 / aozora=1
    expect(kReaderControllerJs, contains('add(2,'));
    expect(kReaderControllerJs, contains('add(3,'));
    expect(kReaderControllerJs, contains('add(1,'));
  });

  test('脚注命中：20px 容错 + 先优先级后距离', () {
    expect(kReaderControllerJs, contains('var radius = 20'));
    expect(
      kReaderControllerJs,
      contains(
        'candidates.sort(function (a, b) { return b.priority - a.priority; })',
      ),
    );
    expect(kReaderControllerJs, contains('if (distance < minDistance)'));
    // 点在矩形内记 0：避免大矩形因为「到中心远」被小标记抢走
    expect(
      kReaderControllerJs,
      contains('rectContains(candidate.rect, docX, docY)'),
    );
  });

  test('点击优先级固定为 脚注 → 链接 → 普通点击', () {
    final fnIndex = kReaderControllerJs.indexOf('reportFootnoteHit(hit)');
    final linkIndex = kReaderControllerJs.indexOf(
      "FlutterBridge.onLinkTap(anchor.href",
    );
    final tapIndex = kReaderControllerJs.indexOf(
      'FlutterBridge.onTap(x, y);\n    return \'tap\'',
    );
    expect(fnIndex, greaterThan(-1));
    expect(linkIndex, greaterThan(fnIndex));
    expect(tapIndex, greaterThan(linkIndex));
  });

  test('脚注索引在每章渲染完成 / 重排后重建', () {
    // reportState（每章 onLoadStop 都会调）和 updateTheme（改字号/转屏）里都要有
    final occurrences = 'buildInteractionMap();'
        .allMatches(kReaderControllerJs)
        .length;
    expect(occurrences, greaterThanOrEqualTo(2));
  });

  test('关键机制存在：双 rAF、token 回传、哨兵 -1', () {
    expect(kReaderControllerJs, contains('function afterPaint'));
    expect(kReaderControllerJs, contains('onEventFinished'));
    expect(kReaderControllerJs, contains('window.readerApi = api'));
  });
}
