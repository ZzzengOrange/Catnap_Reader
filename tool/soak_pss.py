#!/usr/bin/env python3
"""30 章 PSS 长跑驱动器（Stage 3 收尾 L1 / Stage 4 验收复用）。

为什么要单独写：靠 adb 盲点会落到 _hitBusy / 章节边界 / 书首书末，命中率只有 ~27%
（2026-12-06 实测 8/30）。这里改成"先定位到边界、再点、再校验 URL 是否真的变了"，
不依赖运气。

用法（设备已连接、App 已打开阅读页）：
    python tool/soak_pss.py 30

输出：每章一行，最后一行汇总 PSS 增量与真实切换次数。
"""

import json
import os
import re
import subprocess
import sys
import time

ADB = os.environ.get("ADB", "E:/AndroidStudio/sdk/platform-tools/adb.exe")
PKG = "com.zeng0range.catnap"
NODE_EVAL = ["node", "tool/cdp_eval.mjs"]


def sh(args):
    return subprocess.run(args, capture_output=True, text=True).stdout.strip()


def cdp(expr):
    out = sh(NODE_EVAL + [expr])
    return out.splitlines()[-1] if out else ""


def state():
    raw = cdp(
        "var d=document.getElementById('frame-curr').contentDocument;"
        "var g=window.frameApi.debugGeometry();"
        "JSON.stringify({url:d.URL,page:Math.round(d.body.scrollLeft/g.safeWidth),"
        "total:g.pageCount})"
    )
    try:
        return json.loads(raw)
    except Exception:
        return {"url": "", "page": 0, "total": 1}


def pss_mb():
    out = sh([ADB, "shell", "dumpsys", "meminfo", PKG])
    m = re.search(r"TOTAL PSS:\s+(\d+)", out)
    return int(m.group(1)) / 1024.0 if m else 0.0


def goto(page_expr):
    cdp(f"window.frameApi.goToPage(0,{page_expr})")


def tap(x, y):
    sh([ADB, "shell", "input", "tap", str(x), str(y)])


def main():
    n = int(sys.argv[1]) if len(sys.argv) > 1 else 30
    before = pss_mb()
    print(f"PSS 起始：{before:.0f} MB")
    switches = 0
    direction = 1
    for i in range(1, n + 1):
        s0 = state()
        if not s0["url"]:
            print(f"[{i}] 取不到页面状态，跳过")
            continue
        # 定位到当前方向的边界：前进→末页，后退→首页
        goto("g.pageCount-1" if direction > 0 else "0")
        time.sleep(0.35)
        tap(1250, 1600) if direction > 0 else tap(200, 1600)
        time.sleep(1.2)
        s1 = state()
        changed = s1["url"].split("#")[0] != s0["url"].split("#")[0]
        if changed:
            switches += 1
            print(f"[{i}] OK  {s1['url'].split('/')[-1]}  {s1['page'] + 1}/{s1['total']}")
        else:
            # 到书首/书末或点击被合并：换方向，下一次再来
            direction = -direction
            print(f"[{i}] 未切换（已换向 dir={direction}）")
    after = pss_mb()
    print(
        f"\n真实切换 {switches}/{n} 次；PSS {before:.0f} -> {after:.0f} MB "
        f"(delta {after - before:+.1f} MB)"
    )
    if switches:
        print(f"按本次均值外推 30 章：{(after - before) / switches * 30:+.1f} MB")


if __name__ == "__main__":
    main()
