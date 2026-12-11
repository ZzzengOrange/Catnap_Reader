import 'package:catnap/src/web/html_text.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('htmlToPlainText', () {
    test('剥掉标签并保留段落换行', () {
      const html = '<p>第一段</p><p>第二段<br/>换行</p>';

      expect(htmlToPlainText(html), '第一段\n第二段\n换行');
    });

    test('解码命名实体与数字实体', () {
      const html = 'A&amp;B &lt;C&gt; &#39;ok&#39; &#x2014; 完';

      expect(htmlToPlainText(html), "A&B <C> 'ok' — 完");
    });

    test('script / style 的内容不会混进正文', () {
      const html =
          '<style>p{color:red}</style>'
          '<script>alert(1)</script>'
          '<p>正文</p>';

      expect(htmlToPlainText(html), '正文');
    });

    test('空串与纯标签返回空串', () {
      expect(htmlToPlainText(''), '');
      expect(htmlToPlainText('<br><br>'), '');
    });

    test('畸形 HTML 不抛异常', () {
      expect(htmlToPlainText('<p>未闭合 <b>粗体'), '未闭合 粗体');
    });

    test('连续空白被压缩，段落间距保留', () {
      const html = '<p>a    b</p>\n\n\n<p>c</p>';

      expect(htmlToPlainText(html), 'a b\nc');
    });
  });
}
