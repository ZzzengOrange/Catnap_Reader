#!/usr/bin/env python3
"""P2-1 单设备三档矩阵：A 基线 / B 中端模拟 / C 低端模拟。

    python tool/lowend_matrix.py --tiers A,B --out .backup/evidence/p2-matrix.json

每档做四件事：
  1) 重启应用、打开样书，从 logcat 读「首屏就绪」；
  2) 用 CDP 给 WebView 降速（会话级，必须常驻，见 tool/cdp_throttle.mjs）；
  3) 通过目录跳章 3 次，退出后读 `[frame] metrics` 的 switch_p50 / gate_timeout；
  4) 读 `dumpsys meminfo` 的 TOTAL PSS；C 档额外发 RUNNING_LOW 后再读一次。

注意：
- CPU 降速只作用于 WebView 渲染进程，Flutter 首帧与 Rust 解析不受影响；
- `am send-trim-memory` 只投递回调，不会真的回收内存；
- 首屏是**未降速**时测的（降速要在 WebView 建好后才能下发），B/C 档看的是章切换劣化。
"""

import argparse
import json
import os
import re
import subprocess
import sys
import time

ADB = os.environ.get("ADB", "E:/AndroidStudio/sdk/platform-tools/adb.exe")
PKG = "com.zeng0range.catnap"
NODE = "node"

TIERS = {
    # rate: 名义降速；实测有效倍率见 README/调研文档（6x≈3.5x，20x≈16x）
    "A": {"rate": 1, "size": "1440x3168", "trim": None, "wait": 3.0},
    "B": {"rate": 6, "size": "1440x3168", "trim": None, "wait": 3.5},
    "C": {"rate": 20, "size": "1280x2816", "trim": "RUNNING_LOW", "wait": 5.0},
}


def sh(args, timeout=60):
    # logcat 里可能混入非 UTF-8 字节，必须容错，否则整档失败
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


def open_book():
    sh(["shell", "am", "force-stop", PKG])
    sh(["shell", "am", "start", "-n", f"{PKG}/.MainActivity"])
    time.sleep(6)
    tap(381, 954)      # 书架第一本（LTR 样书）
    time.sleep(3)
    tap(721, 2158)     # 详情页「继续阅读」
    time.sleep(9)


def forward(pid):
    sh(["forward", "--remove-all"])
    sh(["forward", "tcp:9223", f"localabstract:webview_devtools_remote_{pid}"])
    time.sleep(0.5)


def pss():
    out = sh(["shell", "dumpsys", "meminfo", PKG])
    m = re.search(r"TOTAL PSS:\s*(\d+)", out)
    if not m:
        m = re.search(r"TOTAL\s+(\d+)", out)
    return int(m.group(1)) // 1024 if m else 0


def start_throttle(rate, hold=180):
    p = subprocess.Popen(
        [NODE, "tool/cdp_throttle.mjs", "--rate", str(rate), "--hold", str(hold)],
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
    )
    line = p.stdout.readline().strip()
    if "ready" not in line:
        p.kill()
        raise RuntimeError(f"降速失败：{line}")
    return p


def toc_jump(index, scale):
    """目录跳章：hamburger → 第 index 条（0 基）。"""
    tap(120 * scale, 276 * scale)
    time.sleep(1.2)
    ys = [975, 1197, 1422]
    tap(250 * scale, ys[index] * scale)
    time.sleep(1.0)


def run_tier(name):
    cfg = TIERS[name]
    scale = 1.0 if cfg["size"] == "1440x3168" else 0.889

    sh(["shell", "wm", "size", cfg["size"]])
    time.sleep(2.5)
    sh(["logcat", "-c"])
    open_book()

    boot = sh(["logcat", "-d"])
    m = re.search(r"首屏就绪 用时=(\d+)ms", boot)
    first_screen = int(m.group(1)) if m else 0

    pid = sh(["shell", "pidof", PKG]).strip()
    forward(pid)
    holder = start_throttle(cfg["rate"])
    try:
        for i in (1, 2, 0):
            toc_jump(i, scale)
            time.sleep(cfg["wait"])
        # 退出阅读器，触发 metrics 汇总
        sh(["shell", "input", "keyevent", "4"])
        time.sleep(2)
        logs = sh(["logcat", "-d"])
        mm = re.findall(r"\[frame\] metrics (.+)", logs)
        metrics = mm[-1] if mm else ""
        switch_p50 = int(re.search(r"switch_p50=(\d+)ms", metrics).group(1)) if "switch_p50" in metrics else -1
        switch_n = int(re.search(r"switch_n=(\d+)", metrics).group(1)) if "switch_n" in metrics else 0
        gate_to = int(re.search(r"gate_timeout=(\d+)", metrics).group(1)) if "gate_timeout" in metrics else -1
        degraded = int(re.search(r"degraded=(\d+)", metrics).group(1)) if "degraded" in metrics else -1
        bridge_to = int(re.search(r"bridge_timeout=(\d+)", metrics).group(1)) if "bridge_timeout" in metrics else -1
        pss_before = pss()
        pss_after = None
        if cfg["trim"]:
            sh(["shell", "am", "send-trim-memory", PKG, cfg["trim"]])
            time.sleep(2.5)
            pss_after = pss()
    finally:
        holder.kill()
        try:
            holder.wait(timeout=5)
        except Exception:
            pass
        sh(["shell", "wm", "size", "reset"])

    return {
        "tier": name,
        "cpu_rate_nominal": cfg["rate"],
        "size": cfg["size"],
        "first_screen_ms": first_screen,
        "switch_p50_ms": switch_p50,
        "switch_n": switch_n,
        "gate_timeout": gate_to,
        "bridge_timeout": bridge_to,
        "degraded": degraded,
        "pss_mb": pss_before,
        "pss_after_trim_mb": pss_after,
        "metrics": metrics,
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--tiers", default="A,B")
    ap.add_argument("--out", default=".backup/evidence/p2-matrix.json")
    args = ap.parse_args()

    rows = []
    for name in [t.strip().upper() for t in args.tiers.split(",") if t.strip()]:
        if name not in TIERS:
            print(f"跳过未知档位 {name}", file=sys.stderr)
            continue
        print(f"== 档位 {name} ==", flush=True)
        try:
            row = run_tier(name)
        except Exception as e:  # 单档失败不影响其他档
            row = {"tier": name, "error": str(e)}
        rows.append(row)
        print(json.dumps(row, ensure_ascii=False), flush=True)

    os.makedirs(os.path.dirname(args.out), exist_ok=True)
    # 按档位合并：增量跑 B 不会覆盖已有的 A/C
    merged = {}
    if os.path.exists(args.out):
        try:
            for r in json.load(open(args.out, encoding="utf-8")):
                merged[r.get("tier")] = r
        except Exception:
            merged = {}
    for r in rows:
        merged[r.get("tier")] = r
    ordered = [merged[k] for k in sorted(merged) if k]
    with open(args.out, "w", encoding="utf-8") as f:
        json.dump(ordered, f, ensure_ascii=False, indent=2)
    rows = ordered

    print("\n| 档 | 名义降速 | 首屏 ms | 切换 P50 ms | 切换次数 | gate 超时 | 降级 | PSS MB | trim 后 PSS |")
    print("|---|---|---|---|---|---|---|---|---|")
    for r in rows:
        if "error" in r:
            print(f"| {r['tier']} | - | 失败：{r['error']} | | | | | | |")
            continue
        print(
            f"| {r['tier']} | {r['cpu_rate_nominal']}x | {r['first_screen_ms']} | "
            f"{r['switch_p50_ms']} | {r['switch_n']} | {r['gate_timeout']} | "
            f"{r['degraded']} | {r['pss_mb']} | {r['pss_after_trim_mb'] if r['pss_after_trim_mb'] else '-'} |"
        )
    print(f"\n已写入 {args.out}")


if __name__ == "__main__":
    main()
