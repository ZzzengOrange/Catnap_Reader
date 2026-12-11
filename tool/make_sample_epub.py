#!/usr/bin/env python3
"""生成合成 EPUB 样书（RTL / LTR 两种模式，共用同一套模块骨架）。

    python tool/make_sample_epub.py --mode ltr
    python tool/make_sample_epub.py --mode rtl

覆盖的「模块」
  cover / nav(目录, 带 fragment) / 文本章 / 图片章 / 注脚章

覆盖的「接口」
  - spine `page-progression-direction`（仅 RTL；Rust 侧 direction==1 的来源）
  - `<html dir="rtl" lang="ar">`（仅 RTL）
  - nav.xhtml 的 toc + 章内 `#anchor`（锚点、目录跳转）
  - `epub:type="noteref"` / `aside epub:type="footnote"`（脚注命中）
  - 章内链接（跨章跳转）
  - `http(s)` 图片与远程字体（用于验证 4A 外链阻断）
  - `https` 外链（用于验证"交给系统浏览器"）

覆盖的「时序约束」
  - 图片章放两张 ~MB 级 JPEG：分页必须等资源（资源门 1200ms 封顶）
  - 远程字体 `@font-face` 指向 http：被阻断后仍要能正常出页数
  - 注脚章把 aside 放在章末：验证"脚注元素不在视口也能命中"
  - LTR 模式额外放一个「跨文件 noteref」：验证边界行为（可能只跳章、不弹窗）
"""

import argparse
import os
import zipfile
from datetime import datetime, timezone

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, ".backup", "testdata", "rxbNSr-test.epub")

AR = (
    "هذه صفحة تجريبية بالعربية لاختبار اتجاه القراءة من اليمين إلى اليسار. "
    "يجب أن يبدأ السطر من اليمين وينتهي عند اليسار، وأن يكون رقم الصفحة الأولى "
    "عند أقصى اليمين. عند التقدم في القراءة ننتقل نحو اليسار."
)
HE = (
    "זהו טקסט בדיקה בעברית. הכיוון הוא מימין לשמאל, והעמוד הראשון נמצא בצד ימין. "
    "התקדמות הקריאה היא שמאלה."
)
ZH = (
    "这是一段用于验证排版的示例文本。分页应当以安全宽度为列宽，"
    "并且在一章之内保持列数稳定；图片迟到时最多等待资源门封顶时间。"
)

CSS_COMMON = """@charset "utf-8";
@font-face {
  font-family: "RemoteFont";
  /* 故意指向外网：用于验证 4A 的 http(s) 阻断（阻断后必须回退系统字体） */
  src: url("https://fonts.example.com/sample.woff2") format("woff2");
}
body { font-family: "RemoteFont", serif; line-height: 1.9; margin: 0 1em; }
p { text-indent: 1.5em; margin: 0.6em 0; }
img { max-width: 100%; height: auto; }
aside[epub|type="footnote"] {
  font-size: 0.85em; border-top: 1px solid #ccc; margin-top: 1.5em; padding-top: 0.5em;
}
.note-ref { vertical-align: super; font-size: 0.75em; }
"""


def xhtml(title: str, body: str, lang: str, rtl: bool) -> str:
    attrs = f'lang="{lang}"' + (' dir="rtl"' if rtl else '')
    return f"""<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" {attrs}>
<head><meta charset="utf-8"/><title>{title}</title>
<link rel="stylesheet" type="text/css" href="../Styles/styles.css"/></head>
<body>{body}</body>
</html>"""


def build(mode: str, out: str) -> None:
    rtl = mode == "rtl"
    lang = "ar" if rtl else "zh"
    para = AR if rtl else ZH

    if not os.path.exists(SRC):
        raise SystemExit(f"缺底图素材：{SRC}")
    src = zipfile.ZipFile(SRC)
    images = [n for n in src.namelist() if n.startswith("OEBPS/Images/") and n.endswith(".jpg")]
    img1 = src.read(images[0])
    img2 = src.read(images[min(1, len(images) - 1)])

    now = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    files: dict[str, bytes] = {}

    files["mimetype"] = b"application/epub+zip"
    files["META-INF/container.xml"] = b"""<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>"""

    css = CSS_COMMON + ("\nhtml, body { direction: rtl; unicode-bidi: embed; }\n" if rtl else "")
    files["OEBPS/Styles/styles.css"] = css.encode("utf-8")
    files["OEBPS/Images/fig1.jpg"] = img1
    files["OEBPS/Images/fig2.jpg"] = img2

    title = "RTL 合成样书" if rtl else "LTR 样书 · 脚注与外链"
    files["OEBPS/Text/CoverPage.xhtml"] = xhtml(
        "封面",
        f'<div style="text-align:center"><h1>{title}</h1>'
        "<p>用于渲染层验收，不用于阅读</p></div>",
        lang,
        rtl,
    ).encode("utf-8")

    files["OEBPS/Text/nav.xhtml"] = xhtml(
        "目录",
        """<nav epub:type="toc" id="toc"><h1>目录</h1><ol>
<li><a href="ch1-text.xhtml">第一章 · 文本与脚注</a></li>
<li><a href="ch2-images.xhtml">第二章 · 图片</a></li>
<li><a href="ch3-notes.xhtml">第三章 · 章末脚注与跨文件引用</a></li>
</ol></nav>""",
        lang,
        rtl,
    ).encode("utf-8")

    # 章 1：正文 + 同章脚注 + 内链 + 外链
    ch1_body = f'<h1 id="top">第一章 · 文本与脚注</h1>'
    ch1_body += "".join(f"<p>{para}（{i}）</p>" for i in range(1, 9))
    ch1_body += (
        '<p>这一段带同章脚注<a class="note-ref" epub:type="noteref" '
        'href="#fn1" id="ref1">[1]</a>，点击应弹出脚注而不是跳章。</p>'
    )
    ch1_body += "".join(f"<p>{para}（{i}）</p>" for i in range(9, 15))
    ch1_body += (
        '<p>这里有一个<a href="ch2-images.xhtml#anchor-mid">跨章内链</a>，'
        '以及一个<a href="https://example.com/article">外部链接</a>。</p>'
    )
    ch1_body += (
        '<aside epub:type="footnote" id="fn1"><p>[1] 这是第一章的脚注内容，'
        "用于验证弹窗、关闭与再次打开。</p></aside>"
    )
    files["OEBPS/Text/ch1-text.xhtml"] = xhtml(
        "第一章", ch1_body, lang, rtl
    ).encode("utf-8")

    # 章 2：大图（时序）+ 锚点
    files["OEBPS/Text/ch2-images.xhtml"] = xhtml(
        "第二章",
        """<h1 id="top">第二章 · 图片</h1>
<p>下面两张图用于验证资源门：分页必须等图片就绪，且最多等 1200ms。</p>
<p><img src="../Images/fig1.jpg" alt="fig1"/></p>
<h2 id="anchor-mid">锚点小节</h2>
<p>这一段是内链落点，用于验证跨章锚点定位。</p>
<p><img src="../Images/fig2.jpg" alt="fig2"/></p>
<p><img src="https://tracker.example.com/pixel.gif" alt="remote"/></p>""",
        lang,
        rtl,
    ).encode("utf-8")

    # 章 3：章末多个脚注 + 跨文件 noteref（边界）
    ch3_body = '<h1 id="top">第三章 · 章末脚注与跨文件引用</h1>'
    ch3_body += "".join(f"<p>{para}（{i}）</p>" for i in range(1, 25))
    ch3_body += (
        '<p>第二个脚注<a class="note-ref" epub:type="noteref" href="#fn2" id="ref2">[2]</a>，'
        '第三个脚注<a class="note-ref" epub:type="noteref" href="#fn3" id="ref3">[3]</a>。</p>'
    )
    ch3_body += (
        '<p>跨文件引用（边界用例）：'
        '<a class="note-ref" epub:type="noteref" href="ch1-text.xhtml#fn1">[4]</a>。</p>'
    )
    ch3_body += "".join(f"<p>{para}（{i}）</p>" for i in range(25, 31))
    ch3_body += (
        '<aside epub:type="footnote" id="fn2"><p>[2] 章末脚注二，元素在视口外，'
        "验证仍能命中。</p></aside>"
        '<aside epub:type="footnote" id="fn3"><p>[3] 章末脚注三，'
        "验证连续打开不同脚注。</p></aside>"
    )
    files["OEBPS/Text/ch3-notes.xhtml"] = xhtml(
        "第三章", ch3_body, lang, rtl
    ).encode("utf-8")

    items = [
        ("nav", "Text/nav.xhtml", "application/xhtml+xml", "nav"),
        ("cover", "Text/CoverPage.xhtml", "application/xhtml+xml", None),
        ("ch1", "Text/ch1-text.xhtml", "application/xhtml+xml", None),
        ("ch2", "Text/ch2-images.xhtml", "application/xhtml+xml", None),
        ("ch3", "Text/ch3-notes.xhtml", "application/xhtml+xml", None),
        ("css", "Styles/styles.css", "text/css", None),
        ("fig1", "Images/fig1.jpg", "image/jpeg", None),
        ("fig2", "Images/fig2.jpg", "image/jpeg", None),
    ]
    manifest = "\n".join(
        f'    <item id="{i}" href="{h}" media-type="{m}"'
        + (f' properties="{p}"' if p else "")
        + "/>"
        for i, h, m, p in items
    )
    spine_attr = ' toc="nav" page-progression-direction="rtl"' if rtl else ' toc="nav"'
    opf = f"""<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid" xml:lang="{lang}">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="bookid">urn:uuid:{'rtl' if rtl else 'ltr'}-synthetic-0001</dc:identifier>
    <dc:title>{title}</dc:title>
    <dc:language>{lang}</dc:language>
    <dc:creator>catnap</dc:creator>
    <meta property="dcterms:modified">{now}</meta>
  </metadata>
  <manifest>
{manifest}
  </manifest>
  <spine{spine_attr}>
    <itemref idref="cover"/>
    <itemref idref="ch1"/>
    <itemref idref="ch2"/>
    <itemref idref="ch3"/>
  </spine>
</package>"""
    files["OEBPS/content.opf"] = opf.encode("utf-8")

    os.makedirs(os.path.dirname(out), exist_ok=True)
    with zipfile.ZipFile(out, "w") as z:
        z.writestr(zipfile.ZipInfo("mimetype"), files["mimetype"], zipfile.ZIP_STORED)
        for name, data in files.items():
            if name != "mimetype":
                z.writestr(name, data, zipfile.ZIP_DEFLATED)

    print(f"已生成 {out}（{os.path.getsize(out)/1024:.0f} KB，{len(files)} 个文件，mode={mode}）")
    print("模块：cover / nav / 文本章(同章脚注+内链+外链) / 图片章 / 章末脚注+跨文件引用")


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--mode", choices=["rtl", "ltr"], default="rtl")
    ap.add_argument("--out", default="")
    args = ap.parse_args()
    out = args.out or os.path.join(
        ROOT, ".backup", "testdata", f"{args.mode}-synthetic.epub"
    )
    build(args.mode, out)


if __name__ == "__main__":
    main()
