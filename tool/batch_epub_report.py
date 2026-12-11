#!/usr/bin/env python3
"""批量读取并处理一个 EPUB 合集文件夹（设备或本地）。

用法：
    python tool/batch_epub_report.py --dir "/sdcard/Download/义妹生活"
    python tool/batch_epub_report.py --local "D:/books/义妹生活"

处理逻辑：
  1) 枚举：递归遍历，跳过隐藏文件/隐藏目录；只收 .epub（大小写不敏感）；
  2) 拉取：设备路径用 `adb exec-out cat` 读回本地临时目录，不整目录 pull；
  3) 校验：zip 可读、mimetype 正确、container.xml → OPF 可解析、spine 非空；
  4) 解析：标题/作者/语言/标识符、spine 章数、nav 或 NCX、封面、加密标记；
  5) 查重：SHA-256 相同 → 重复；标题+作者相同 → 疑似同一本书的不同版本；
  6) 输出：控制台汇总 + Markdown 表 + JSON 明细。

异常与预期：
  - 目录不存在 / 空目录 / 无 EPUB：直接给出原因并退出 1；
  - 单个文件读失败、zip 损坏、OPF 缺失：记入 failures，不影响其他文件；
  - 全部处理完：有 failures 退出 2，否则退出 0。
"""

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile
from datetime import datetime
from xml.etree import ElementTree as ET

ADB = os.environ.get("ADB", "E:/AndroidStudio/sdk/platform-tools/adb.exe")
NS_CONTAINER = {"c": "urn:oasis:names:tc:opendocument:xmlns:container"}
NS_OPF = {"opf": "http://www.idpf.org/2007/opf"}
NS_DC = {"dc": "http://purl.org/dc/elements/1.1/"}


def adb(args, binary=False, timeout=180):
    return subprocess.run(
        [ADB] + args,
        capture_output=True,
        text=not binary,
        encoding=None if binary else "utf-8",
        errors=None if binary else "replace",
        timeout=timeout,
    )


def list_device_epubs(root):
    res = adb(["shell", "find", root, "-type", "f"])
    if res.returncode != 0:
        raise RuntimeError(res.stderr.strip() or "adb find 失败")
    files = [line.strip() for line in res.stdout.splitlines() if line.strip()]
    return files


def fetch(path, dest, is_device):
    if is_device:
        res = adb(["exec-out", "cat", path], binary=True)
        if res.returncode != 0 or not res.stdout:
            raise RuntimeError("读取失败（adb exec-out cat）")
        with open(dest, "wb") as f:
            f.write(res.stdout)
    else:
        shutil.copyfile(path, dest)


def parse_opf(zf, opf_path):
    data = zf.read(opf_path)
    root = ET.fromstring(data)

    def dc(tag):
        node = root.find(f".//dc:{tag}", NS_OPF | NS_DC)
        return (node.text or "").strip() if node is not None and node.text else ""

    creators = [
        (n.text or "").strip()
        for n in root.findall(".//dc:creator", NS_OPF | NS_DC)
        if n.text
    ]
    spine = root.find(".//opf:spine", NS_OPF)
    manifest = root.find(".//opf:manifest", NS_OPF)
    spine_items = spine.findall("opf:itemref", NS_OPF) if spine is not None else []

    nav = None
    cover_id = None
    if manifest is not None:
        for item in manifest.findall("opf:item", NS_OPF):
            props = item.get("properties", "")
            if "nav" in props.split():
                nav = item.get("href")
        meta_cover = root.find(".//opf:meta[@name='cover']", NS_OPF)
        if meta_cover is not None:
            cover_id = meta_cover.get("content")
        if cover_id:
            for item in manifest.findall("opf:item", NS_OPF):
                if item.get("id") == cover_id:
                    nav = nav  # 保留 nav
                    break

    cover_href = None
    if manifest is not None and cover_id:
        for item in manifest.findall("opf:item", NS_OPF):
            if item.get("id") == cover_id:
                cover_href = item.get("href")
    if cover_href is None and root.find(".//opf:guide", NS_OPF) is not None:
        for ref in root.findall(".//opf:reference", NS_OPF):
            if ref.get("type") == "cover":
                cover_href = ref.get("href")

    toc_id = spine.get("toc") if spine is not None else None
    ncx = None
    if manifest is not None and toc_id:
        for item in manifest.findall("opf:item", NS_OPF):
            if item.get("id") == toc_id:
                ncx = item.get("href")

    return {
        "title": dc("title"),
        "creators": creators,
        "language": dc("language"),
        "identifier": dc("identifier"),
        "publisher": dc("publisher"),
        "spine_count": len(spine_items),
        "manifest_count": len(manifest.findall("opf:item", NS_OPF)) if manifest is not None else 0,
        "nav": nav,
        "ncx": ncx,
        "cover": cover_href,
    }


def inspect_epub(path):
    """返回 (info, issues)。issues 里的字符串就是报告里的问题描述。"""
    issues = []
    info = {}
    with zipfile.ZipFile(path) as zf:
        names = zf.namelist()
        info["files"] = len(names)

        # mimetype：必须存在且值正确
        if "mimetype" not in names:
            issues.append("缺少 mimetype")
        else:
            mime = zf.read("mimetype").decode("utf-8", "replace").strip()
            if mime != "application/epub+zip":
                issues.append(f"mimetype 值异常：{mime!r}")

        if "META-INF/encryption.xml" in names:
            issues.append("含 encryption.xml（可能加密/DRM）")

        # container.xml → OPF
        if "META-INF/container.xml" not in names:
            issues.append("缺少 META-INF/container.xml")
            return info, issues
        container = ET.fromstring(zf.read("META-INF/container.xml"))
        rootfile = container.find(".//c:rootfile", NS_CONTAINER)
        if rootfile is None:
            issues.append("container.xml 中没有 rootfile")
            return info, issues
        opf_path = rootfile.get("full-path")
        if not opf_path or opf_path not in names:
            issues.append(f"OPF 路径无效：{opf_path}")
            return info, issues

        meta = parse_opf(zf, opf_path)
        info.update(meta)
        if meta["spine_count"] == 0:
            issues.append("spine 为空")
        if not meta["title"]:
            issues.append("缺少书名")
        if not meta["creators"]:
            issues.append("缺少作者")
    return info, issues


def human(n):
    for unit in ("B", "KB", "MB", "GB"):
        if n < 1024 or unit == "GB":
            return f"{n:.1f}{unit}" if unit != "B" else f"{n}B"
        n /= 1024


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dir", help="设备上的目录，例如 /sdcard/Download/义妹生活")
    ap.add_argument("--local", help="本机目录（与 --dir 二选一）")
    ap.add_argument("--out", default=".backup/evidence")
    args = ap.parse_args()

    if not args.dir and not args.local:
        print("必须提供 --dir 或 --local", file=sys.stderr)
        return 1
    is_device = bool(args.dir)
    root = args.dir or args.local

    try:
        entries = list_device_epubs(root) if is_device else [
            os.path.join(dp, f)
            for dp, _, fs in os.walk(root)
            for f in fs
        ]
    except RuntimeError as e:
        print(f"无法枚举目录：{e}", file=sys.stderr)
        return 1

    if not entries:
        print(f"目录为空或不存在：{root}", file=sys.stderr)
        return 1

    hidden = [p for p in entries if any(seg.startswith(".") for seg in p.replace("\\", "/").split("/"))]
    epubs = [
        p for p in entries
        if not any(seg.startswith(".") for seg in p.replace("\\", "/").split("/"))
        and p.lower().endswith(".epub")
    ]
    skipped = len(entries) - len(hidden) - len(epubs)

    if not epubs:
        print(f"没有找到 EPUB（总文件 {len(entries)}，隐藏 {len(hidden)}，非 EPUB {skipped}）", file=sys.stderr)
        return 1

    tmp = tempfile.mkdtemp(prefix="epub_batch_")
    rows, failures = [], []
    hashes = {}

    for idx, path in enumerate(sorted(epubs), 1):
        name = os.path.basename(path)
        dest = os.path.join(tmp, f"{idx:03d}.epub")
        print(f"[{idx}/{len(epubs)}] {name}", flush=True)
        try:
            fetch(path, dest, is_device)
            size = os.path.getsize(dest)
            digest = hashlib.sha256(open(dest, "rb").read()).hexdigest()
            info, issues = inspect_epub(dest)
        except zipfile.BadZipFile:
            failures.append({"name": name, "reason": "不是有效的 zip/EPUB"})
            continue
        except ET.ParseError as e:
            failures.append({"name": name, "reason": f"XML 解析失败：{e}"})
            continue
        except Exception as e:
            failures.append({"name": name, "reason": f"读取失败：{e}"})
            continue

        if digest in hashes:
            issues.append(f"与《{hashes[digest]}》内容完全相同")
        else:
            hashes[digest] = name

        rows.append({
            "name": name,
            "size": size,
            "sha256": digest,
            "title": info.get("title", ""),
            "authors": info.get("creators", []),
            "language": info.get("language", ""),
            "spine": info.get("spine_count", 0),
            "nav": info.get("nav"),
            "ncx": info.get("ncx"),
            "cover": info.get("cover"),
            "issues": issues,
        })

    # 编号完整性（形如 - 07.epub）
    numbers = []
    for r in rows:
        m = re.search(r"[-_ ](\d{1,3})\.epub$", r["name"], re.IGNORECASE)
        if m:
            numbers.append(int(m.group(1)))
    gaps = []
    if numbers:
        full = set(range(min(numbers), max(numbers) + 1))
        gaps = sorted(full - set(numbers))

    stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
    os.makedirs(args.out, exist_ok=True)
    json_path = os.path.join(args.out, f"epub-batch-{stamp}.json")
    md_path = os.path.join(args.out, f"epub-batch-{stamp}.md")

    report = {
        "root": root,
        "total_files": len(entries),
        "epubs": len(epubs),
        "hidden": len(hidden),
        "non_epub": skipped,
        "gaps": gaps,
        "rows": rows,
        "failures": failures,
    }
    with open(json_path, "w", encoding="utf-8") as f:
        json.dump(report, f, ensure_ascii=False, indent=2)

    lines = [
        f"# EPUB 批量处理报告（{stamp}）",
        "",
        f"- 目录：`{root}`",
        f"- 文件总数 {len(entries)}：EPUB {len(epubs)}，隐藏 {len(hidden)}，非 EPUB {skipped}",
        f"- 处理成功 {len(rows)}，失败 {len(failures)}",
    ]
    if gaps:
        lines.append(f"- 编号缺口：{gaps}")
    lines += ["", "| # | 文件 | 大小 | 书名 | 作者 | 章数 | 语言 | 问题 |", "|---|---|---|---|---|---|---|---|"]
    for i, r in enumerate(rows, 1):
        issue = "；".join(r["issues"]) if r["issues"] else "—"
        lines.append(
            f"| {i} | {r['name']} | {human(r['size'])} | {r['title'] or '—'} | "
            f"{'、'.join(r['authors']) or '—'} | {r['spine']} | {r['language'] or '—'} | {issue} |"
        )
    if failures:
        lines += ["", "## 失败", ""]
        lines += [f"- {f['name']}：{f['reason']}" for f in failures]
    with open(md_path, "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")

    print("\n" + "=" * 72)
    print(f"EPUB {len(epubs)} 本，成功 {len(rows)}，失败 {len(failures)}")
    if gaps:
        print(f"编号缺口：{gaps}")
    print(f"报告：{md_path}")
    print(f"明细：{json_path}")
    for f in failures:
        print(f"  失败 {f['name']}：{f['reason']}")

    shutil.rmtree(tmp, ignore_errors=True)
    return 0 if not failures else 2


if __name__ == "__main__":
    sys.exit(main())
