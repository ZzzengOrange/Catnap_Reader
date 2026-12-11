#!/usr/bin/env python3
"""P2-2 恢复能力的自动判定：崩溃 → 恢复耗时 → 位置是否一致。

    python tool/p2_recovery.py --out .backup/evidence/p2-recovery.json

判定口径：
  - 耗时 = 日志里「渲染进程终止」到「重建完成」的毫秒差；
  - 位置 = 两条日志里的「章=X 页=Y」必须完全一致；
  - 恢复后必须能取到几何（说明 WebView 真的活了，而不是白屏占位）。
"""

import argparse
import json
import os
import re
import subprocess
import time
from datetime import datetime

ADB = os.environ.get("ADB", "E:/AndroidStudio/sdk/platform-tools/adb.exe")
PKG = "com.zeng0range.catnap"


def sh(args, timeout=60):
    return subprocess.run(
        [ADB] + args,
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=timeout,
    ).stdout


def tap(x, y):
    sh(["shell", "input", "tap", str(int(x)), str(int(y))])


def forward():
    pid = sh(["shell", "pidof", PKG]).strip()
    sh(["forward", "--remove-all"])
    sh(["forward", "tcp:9223", f"localabstract:webview_devtools_remote_{pid}"])


def eval_js(expr):
    return subprocess.run(
        ["node", "tool/cdp_eval.mjs", expr],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=30,
    ).stdout.strip()


def parse_ts(line):
    m = re.match(r"(\d\d-\d\d \d\d:\d\d:\d\d\.\d\d\d)", line)
    return datetime.strptime(m.group(1), "%m-%d %H:%M:%S.%f") if m else None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=".backup/evidence/p2-recovery.json")
    args = ap.parse_args()

    sh(["shell", "wm", "size", "reset"])
    time.sleep(2)
    sh(["shell", "am", "force-stop", PKG])
    sh(["shell", "am", "start", "-n", f"{PKG}/.MainActivity"])
    time.sleep(6)
    tap(381, 954)
    time.sleep(3)
    tap(721, 2158)
    time.sleep(9)

    # 定位到第三章第 5 页（有内容、页数多，便于比对）
    tap(120, 276)
    time.sleep(1.2)
    tap(250, 1422)
    time.sleep(3.5)
    forward()
    eval_js("window.frameApi.goToPage(0,4)")
    time.sleep(0.8)

    before = eval_js(
        "var d=document.getElementById('frame-curr').contentDocument;"
        "var g=window.frameApi.debugGeometry();"
        "JSON.stringify({url:d.URL.split('/').pop(),"
        "page:Math.round(d.body.scrollLeft/g.safeWidth),pages:g.pageCount})"
    )

    sh(["logcat", "-c"])
    subprocess.run(
        ["node", "tool/cdp_crash.mjs"],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=20,
    )

    deadline = time.time() + 12
    logs = ""
    while time.time() < deadline:
        time.sleep(0.8)
        logs = sh(["logcat", "-d"])
        if "重建完成" in logs:
            break

    line_gone = next((l for l in logs.splitlines() if "渲染进程终止" in l), "")
    line_done = next((l for l in logs.splitlines() if "重建完成" in l), "")
    recover_ms = -1
    if line_gone and line_done:
        t1, t2 = parse_ts(line_gone), parse_ts(line_done)
        if t1 and t2:
            recover_ms = int((t2 - t1).total_seconds() * 1000)

    m_gone = re.search(r"章=(\d+)\s*页=(\d+)", line_gone)
    m_done = re.search(r"续读\s*#(\d+)\s*第\s*(\d+)\s*页", line_done)
    same_position = bool(
        m_gone and m_done
        and m_gone.group(1) == m_done.group(1)
        and m_gone.group(2) == m_done.group(2)
    )

    forward()
    after = eval_js(
        "var d=document.getElementById('frame-curr').contentDocument;"
        "var g=window.frameApi.debugGeometry();"
        "JSON.stringify({url:d.URL.split('/').pop(),"
        "page:Math.round(d.body.scrollLeft/g.safeWidth),pages:g.pageCount})"
    )

    result = {
        "recover_ms": recover_ms,
        "same_position": same_position,
        "before": before,
        "after": after,
        "alive": after not in ("", "null"),
        "log_gone": line_gone.strip(),
        "log_done": line_done.strip(),
    }

    os.makedirs(os.path.dirname(args.out), exist_ok=True)
    with open(args.out, "w", encoding="utf-8") as f:
        json.dump(result, f, ensure_ascii=False, indent=2)

    print(json.dumps(result, ensure_ascii=False, indent=2))
    print(f"\n恢复 {recover_ms}ms，位置一致={same_position}，存活={result['alive']}")
    print(f"已写入 {args.out}")


if __name__ == "__main__":
    main()
