#!/usr/bin/env python3
"""P2 总验收：读取三份证据 JSON，按固化判据给出 PASS/FAIL。

    python tool/p2_acceptance.py
    python tool/p2_acceptance.py --dir .backup/evidence

判据来源：P2-1 ~ P2-5 的实测（见 2026-12-08-P2-*.md）。刻意不用绝对 PSS 阈值，
因为本机文本章基线就 590MB，绝对值没有迁移意义；只用增量与倍率。
"""

import argparse
import json
import os
import sys

# 判据：每一条都能对应到一次实测，改阈值必须同步改文档
LIMITS = {
    "first_screen_ms": 500,      # A 档首屏（实测 370–453）
    "switch_p50_a_ms": 200,      # A 档章切换 P50（实测 145）
    "ratio_b_max": 2.0,          # B/A 倍率（实测 1.20）
    "ratio_c_max": 3.0,          # C/A 倍率（实测 2.34）
    "gate_timeout_max": 0,       # 各档资源门超时
    "bridge_timeout_c_max": 1,   # C 档已知偶发 1 次（20x 降速下 1s 桥超时偏紧）
    "image_delta_mb_max": 50,    # 图片章峰值增量（实测 34）
    "recover_ms_max": 500,       # 渲染进程恢复（实测 128–169）
}


def load(path):
    if not os.path.exists(path):
        return None
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dir", default=".backup/evidence")
    args = ap.parse_args()

    matrix = load(os.path.join(args.dir, "p2-matrix.json")) or []
    image = load(os.path.join(args.dir, "p2-image-peak.json")) or {}
    recovery = load(os.path.join(args.dir, "p2-recovery.json")) or {}

    tiers = {r.get("tier"): r for r in matrix if "tier" in r}
    checks = []

    def check(name, ok, detail):
        checks.append((name, bool(ok), detail))

    a, b, c = tiers.get("A", {}), tiers.get("B", {}), tiers.get("C", {})

    check(
        "A 档首屏",
        a.get("first_screen_ms", 9999) <= LIMITS["first_screen_ms"],
        f"{a.get('first_screen_ms')}ms ≤ {LIMITS['first_screen_ms']}ms",
    )
    check(
        "A 档章切换 P50",
        a.get("switch_p50_ms", 9999) <= LIMITS["switch_p50_a_ms"],
        f"{a.get('switch_p50_ms')}ms ≤ {LIMITS['switch_p50_a_ms']}ms",
    )

    ratio_b = (b.get("switch_p50_ms", 0) / a["switch_p50_ms"]) if a.get("switch_p50_ms") else 0
    ratio_c = (c.get("switch_p50_ms", 0) / a["switch_p50_ms"]) if a.get("switch_p50_ms") else 0
    check("B/A 切换倍率", 0 < ratio_b <= LIMITS["ratio_b_max"], f"{ratio_b:.2f}x ≤ {LIMITS['ratio_b_max']}x")
    check("C/A 切换倍率", 0 < ratio_c <= LIMITS["ratio_c_max"], f"{ratio_c:.2f}x ≤ {LIMITS['ratio_c_max']}x")

    for name, row in (("A", a), ("B", b), ("C", c)):
        check(
            f"{name} 档 gate 超时",
            row.get("gate_timeout", 1) == LIMITS["gate_timeout_max"],
            f"{row.get('gate_timeout')} == {LIMITS['gate_timeout_max']}",
        )

    check(
        "C 档桥超时",
        0 <= c.get("bridge_timeout", 99) <= LIMITS["bridge_timeout_c_max"],
        f"{c.get('bridge_timeout')} ≤ {LIMITS['bridge_timeout_c_max']}",
    )

    check(
        "图片章峰值增量",
        0 < image.get("delta_peak_mb", 9999) <= LIMITS["image_delta_mb_max"],
        f"{image.get('delta_peak_mb')}MB ≤ {LIMITS['image_delta_mb_max']}MB",
    )

    check(
        "渲染进程恢复耗时",
        0 < recovery.get("recover_ms", 9999) <= LIMITS["recover_ms_max"],
        f"{recovery.get('recover_ms')}ms ≤ {LIMITS['recover_ms_max']}ms",
    )
    check("恢复位置一致", recovery.get("same_position") is True, str(recovery.get("same_position")))
    check("恢复后存活", recovery.get("alive") is True, str(recovery.get("alive")))

    width = max(len(n) for n, _, _ in checks) + 2
    print(f"{'检查项'.ljust(width)}结果   详情")
    print("-" * (width + 40))
    failed = 0
    for name, ok, detail in checks:
        if not ok:
            failed += 1
        print(f"{name.ljust(width)}{'PASS' if ok else 'FAIL'}   {detail}")

    print(f"\n{len(checks) - failed}/{len(checks)} 通过")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
