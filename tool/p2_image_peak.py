#!/usr/bin/env python3
"""P2-5 图片章内存峰值测量。

    python tool/p2_image_peak.py --out .backup/evidence/p2-image-peak.json

流程：
  1) 重启 → 打开 LTR 样书 → 目录跳第一章（纯文本）→ 稳定后取基线；
  2) 目录跳第二章（两张 MB 级 JPEG + 远程像素）→ 每 400ms 采一次 PSS，共 10s；
  3) 输出峰值、稳定值、以及 EGL / Native / Unknown 三个大头的变化。

为什么不用固定 sleep 取一个点：图片解码是异步的，峰值往往在 1–3s 之间，
单点采样容易漏掉。脚本取整个窗口的最大值。
"""

import argparse
import json
import os
import re
import subprocess
import time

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


def pid():
    return sh(["shell", "pidof", PKG]).strip()


def detail():
    """返回 PSS 明细（KB）：total / egl / native / unknown。"""
    out = sh(["shell", "dumpsys", "meminfo", pid()])
    def grab(pattern, default=0):
        m = re.search(pattern, out)
        return int(m.group(1)) if m else default
    return {
        "total": grab(r"TOTAL\s+(\d+)"),
        "egl": grab(r"EGL mtrack\s+(\d+)"),
        "native": grab(r"Native Heap\s+(\d+)"),
        "unknown": grab(r"Unknown\s+(\d+)"),
    }


def toc(index, scale=1.0):
    tap(120 * scale, 276 * scale)
    time.sleep(1.2)
    ys = [975, 1197, 1422]
    tap(250 * scale, ys[index] * scale)
    time.sleep(0.8)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=".backup/evidence/p2-image-peak.json")
    ap.add_argument("--seconds", type=float, default=10.0)
    args = ap.parse_args()

    sh(["shell", "wm", "size", "reset"])
    time.sleep(2)
    sh(["shell", "am", "force-stop", PKG])
    sh(["shell", "am", "start", "-n", f"{PKG}/.MainActivity"])
    time.sleep(6)
    tap(381, 954)    # 书架第一本
    time.sleep(3)
    tap(721, 2158)   # 继续阅读
    time.sleep(9)

    # 基线：第一章（纯文本，5 页）
    toc(0)
    time.sleep(3)
    base = detail()

    # 图片章：连续采样
    toc(1)
    samples = []
    t0 = time.time()
    while time.time() - t0 < args.seconds:
        samples.append(detail())
        time.sleep(0.4)

    peak = max(samples, key=lambda s: s["total"])
    final = samples[-1]
    result = {
        "baseline_text": base,
        "peak_image": peak,
        "final_image": final,
        "delta_peak_mb": round((peak["total"] - base["total"]) / 1024, 1),
        "delta_final_mb": round((final["total"] - base["total"]) / 1024, 1),
        "delta_egl_mb": round((peak["egl"] - base["egl"]) / 1024, 1),
        "delta_native_mb": round((peak["native"] - base["native"]) / 1024, 1),
        "samples": len(samples),
    }

    os.makedirs(os.path.dirname(args.out), exist_ok=True)
    with open(args.out, "w", encoding="utf-8") as f:
        json.dump(result, f, ensure_ascii=False, indent=2)

    print(json.dumps(result, ensure_ascii=False, indent=2))
    print("\n| 指标 | 文本章基线 | 图片章峰值 | 图片章稳定 | 峰值增量 |")
    print("|---|---|---|---|---|")
    for key, label in (("total", "PSS"), ("egl", "EGL"), ("native", "Native"), ("unknown", "Unknown")):
        print(
            f"| {label} | {base[key]//1024}MB | {peak[key]//1024}MB | "
            f"{final[key]//1024}MB | {(peak[key]-base[key])//1024}MB |"
        )
    print(f"\n已写入 {args.out}")


if __name__ == "__main__":
    main()
