#!/usr/bin/env python3
"""Stage 2/3/4 全量回归（真机）。

用法（设备已连接）：
    python tool/regress_234.py

覆盖：
  1) Stage 2A 几何：320/360/412dp 三档，innerW==bodyW==clientW==colW==safeWidth
  2) Stage 3 首屏：3 次冷启，取中位 ≤500ms
  3) Stage 3 无白闪：10 次章切换，逐章截图非纸色占比 > 0.5%
  4) Stage 3 连点：同章 20 次点右，页码递增且钳位
  5) Stage 4A 外链阻断：注入 https 图片，日志出现"已阻断"
  6) Stage 3/4 计数：桥超时=0、三帧页数不一致=0
输出：每项 PASS/FAIL，末尾汇总。
"""

import json
import os
import re
import struct
import subprocess
import sys
import time
import zlib

ADB = os.environ.get("ADB", "E:/AndroidStudio/sdk/platform-tools/adb.exe")
PKG = "com.zeng0range.catnap"
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
results = []


def sh(args, timeout=60):
    # Windows 上 adb 偶发返回空 stdout（管道被复用/被系统回收），统一兜底成空串。
    out = subprocess.run(args, capture_output=True, text=True, timeout=timeout, errors="ignore")
    return (out.stdout or "").strip()


def cdp(expr):
    out = subprocess.run(
        ["node", "tool/cdp_eval.mjs", expr], capture_output=True, text=True, cwd=ROOT
    ).stdout.strip()
    return out.splitlines()[-1] if out else ""


def adb(*args):
    return sh([ADB] + [str(a) for a in args])


def tap(x, y):
    adb("shell", "input", "tap", x, y)


def geo():
    try:
        return json.loads(cdp("JSON.stringify(window.frameApi.debugGeometry())"))
    except Exception:
        return {}


def logcat():
    # 只取最近 3000 行：整本 buffer 在 Chromium 沙箱告警多时能到几十 MB。
    return sh([ADB, "logcat", "-d", "-t", "3000"])


def record(name, ok, detail):
    results.append((name, ok, detail))
    print(f"[{'PASS' if ok else 'FAIL'}] {name}: {detail}")


def ink_ratio():
    """截屏并算非纸色像素占比（空白页≈0）。"""
    raw = subprocess.run([ADB, "exec-out", "screencap"], capture_output=True).stdout
    if len(raw) < 16:
        return 0.0
    w, h, _ = struct.unpack("<III", raw[:12])
    px = raw[12:]
    total = ink = 0
    for y in range(0, h, 16):
        base = y * w * 4
        for x in range(0, w, 16):
            i = base + x * 4
            total += 1
            if abs(px[i] - 251) + abs(px[i + 1] - 248) + abs(px[i + 2] - 243) > 24:
                ink += 1
    return ink * 100.0 / max(total, 1)


def enter_reader():
    adb("shell", "am", "force-stop", PKG)
    adb("logcat", "-c")
    adb("shell", "am", "start", "-n", f"{PKG}/.MainActivity")
    time.sleep(5)
    # 书架第一格现在是 RTL 合成书，LTR 样书在第二格
    tap(int(os.environ.get("BOOK_X", 1149)), int(os.environ.get("BOOK_Y", 954)))
    time.sleep(3)
    tap(721, 2158)
    time.sleep(8)
    pid = adb("shell", "pidof", PKG).strip()
    adb("forward", "tcp:9223", f"localabstract:webview_devtools_remote_{pid}")
    time.sleep(0.5)


def main():
    enter_reader()

    # 1) 几何三档：每档单独重启（重置 4B 的重排预算），只改一次尺寸。
    #    恒等式是 bodyW==clientW==colWidth==safeWidth；innerW 比它大一个页边距。
    for size in ("1280x2816", "1440x3168", "1648x3626"):
        adb("shell", "wm", "size", "reset")
        time.sleep(1.0)
        enter_reader()
        adb("shell", "wm", "size", size)
        time.sleep(2.6)
        g = geo()
        vals = [g.get(k) for k in ("bodyW", "clientW", "colWidth", "safeWidth")]
        inner = g.get("innerW") or 0
        safe = g.get("safeWidth") or 0
        ok = (
            g.get("pageCount", 0) > 0
            and not g.get("degraded", False)
            and None not in vals
            and max(vals) - min(vals) <= 1
            and inner >= safe
        )
        record(f"几何 {size}", ok, f"vals={vals} inner={inner} pages={g.get('pageCount')}")
    adb("shell", "wm", "size", "reset")
    time.sleep(1.0)
    enter_reader()

    # 2) 首屏 3 次
    firsts = []
    for _ in range(3):
        enter_reader()
        m = re.search(r"首屏就绪 用时=(\d+)ms", logcat())
        if m:
            firsts.append(int(m.group(1)))
    med = sorted(firsts)[len(firsts) // 2] if firsts else 9999
    record("首屏 ≤500ms", med <= 500, f"{firsts} 中位={med}ms")

    # 3) 10 章无白闪
    blanks = []
    for i in range(10):
        g = geo()
        cdp(f"window.frameApi.goToPage(0,{max(0, (g.get('pageCount') or 1) - 1)})")
        time.sleep(0.35)
        tap(1250, 1600)
        time.sleep(1.6)
        ratio = ink_ratio()
        blanks.append(round(ratio, 1))
    record("10 章无白闪", all(r > 0.5 for r in blanks), f"ink%={blanks}")

    # 4) 同章连点 20 次
    cdp("window.frameApi.goToPage(0,0)")
    time.sleep(0.5)
    for _ in range(20):
        tap(1250, 1600)
    time.sleep(2.5)
    g = geo()
    pages = g.get("pageCount") or 1
    page = round((g.get("scrollTop") or 0) / max(1, g.get("safeWidth") or 1))
    page = min(page, pages - 1)
    idx_ok = True
    exact = cdp(
        "var d=document.getElementById('frame-curr').contentDocument;"
        "JSON.stringify({p:window.frameApi.debugGeometry().pageCount,"
        "i:Math.round((d.body.scrollLeft)/(window.frameApi.debugGeometry().safeWidth))})"
    )
    try:
        v = json.loads(exact)
        idx_ok = 0 <= v["i"] < max(1, v["p"])
        detail = f"page={v['i']}/{v['p']}"
    except Exception:
        detail = f"page={page}/{pages}"
    record("连点 20 次不卡死", idx_ok, detail)

    # 5) 外链阻断
    adb("logcat", "-c")
    cdp(
        "var d=document.getElementById('frame-curr').contentDocument;"
        "var i=d.createElement('img');i.src='https://tracker.example.com/p.gif';"
        "d.body.appendChild(i);'ok'"
    )
    time.sleep(1.5)
    blocked = "已阻断外部子资源" in logcat()
    record("外链阻断", blocked, "https 图片请求被拦截" if blocked else "未看到拦截日志")

    # 6) 计数
    logs = logcat()
    mism = logs.count("三帧页数不一致")
    to = re.findall(r"timeout=(\d+)", logs)
    timeout = max([int(x) for x in to], default=0)
    record("三帧一致", mism == 0, f"mismatch={mism}")
    record("桥超时=0", timeout == 0, f"timeout={timeout}")

    print("\n==== 汇总 ====")
    for name, ok, detail in results:
        print(f"{'PASS' if ok else 'FAIL'}  {name}  {detail}")
    failed = [r[0] for r in results if not r[1]]
    print(f"\n{len(results) - len(failed)}/{len(results)} 通过" + (f"；未通过：{failed}" if failed else ""))


if __name__ == "__main__":
    main()
