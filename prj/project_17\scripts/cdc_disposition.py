#!/usr/bin/env python3
"""cdc_disposition.py -- 把 report_cdc -details 的每条 CDC 归到归属模块并给出处置

PC1 在 issue #28 要求"逐项交代原始报告里的 43 条 CDC-1 Critical，标明已修复路径及
剩余路径的结构和证据"。本脚本只读 `out/impl_cdc.rpt`，不启动 Vivado。

输出 docs/CDC_DISPOSITION.md：
  - 汇总表（按规则 × 归属模块）
  - 明细表（每条：规则 / 严重度 / 源单元 / 宿单元 / 归属 / 处置）
"""
import os
import re
import sys
from collections import Counter, defaultdict

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RPT = os.path.join(ROOT, "out", "impl_cdc.rpt")
DST = os.path.join(ROOT, "docs", "CDC_DISPOSITION.md")

# 归属判定：先匹配 IP（顺序重要，u_mb_ctrl 里含 u_ctrl 子串）
OWNERS = [
    ("aurora",   re.compile(r"u_aurora_[abc]\b")),
    ("mig",      re.compile(r"\bu_ddr4\b|u_ddr4/|ddr4_0")),
    ("microblaze", re.compile(r"u_mb_ctrl/mb_ctrl_i/(microblaze_0|mdm_1|lmb|ilmb|dlmb|xbar|axi_uartlite|rst_100m|proc_sys_reset)")),
    ("vio",      re.compile(r"u_vio_(ddr|g2)")),
    ("xpm_fifo", re.compile(r"u_fifo_[a-z0-9_]+/gnuram_async_fifo|xpm_fifo_base_inst")),
    ("xpm_cdc",  re.compile(r"u_cdc_[a-z0-9_]+|u_hs_[a-z0-9_]+")),
    ("snapshot", re.compile(r"u_snap_[a-z0-9_]+")),
    ("self_rtl", re.compile(r"\b(u_gate|u_ddr_wr|u_ddr_rd|u_pool|u_desc|u_vio)\b")),
]

DISPOSITION = {
    "aurora":     "vendor IP（Aurora 64b66b）内部复位/时钟桥，XCI 原样使用，不在本设计修改范围；结构为厂商 XPM/专用逻辑",
    "mig":        "vendor IP（MIG DDR4 PHY/控制器）内部，XCI 原样使用；结构为厂商校准/PHY 逻辑",
    "microblaze": "vendor IP（MicroBlaze/LMB/调试/中断）内部，BD 原样生成；结构为厂商复位同步器",
    "vio":        "vendor 调试核（VIO）内部",
    "xpm_fifo":   "本设计实例化的 XPM 异步 FIFO：格雷指针 + 4 级同步，属 CDC 合法形式之一",
    "xpm_cdc":    "本设计的 XPM_CDC 宏（single/array_single/handshake）：带 ASYNC_REG 与 scoped 约束",
    "snapshot":   "本设计的 xpm_cdc_handshake 快照桥：4 相握手，数据稳定后传",
    "self_rtl":   "自研 RTL：需逐条看结构（应为 2FF/XPM 同步器）",
    "unknown":    "未能归类，需人工复核",
}


def owner_of(cell):
    for name, pat in OWNERS:
        if pat.search(cell):
            return name
    return "unknown"


def main():
    if not os.path.exists(RPT):
        print("MISSING %s" % RPT)
        return 1

    with open(RPT, "r", encoding="utf-8", errors="replace") as f:
        lines = f.read().splitlines()

    rows = []
    for ln in lines:
        s = ln.strip()
        if not re.match(r"^\d+\s+CDC-\d+\s+(Critical|Warning|Info)", s):
            continue
        parts = re.split(r"\s{2,}", s)
        if len(parts) < 5:
            continue
        # 典型：[row, ID, severity, description, depth, exception, source, dest]
        rid = parts[1] if len(parts) > 1 else "?"
        sev = parts[2] if len(parts) > 2 else "?"
        desc = parts[3] if len(parts) > 3 else ""
        src = parts[-2] if len(parts) >= 2 else ""
        dst = parts[-1] if len(parts) >= 1 else ""
        own = owner_of(src + " " + dst)
        rows.append({"id": rid, "sev": sev, "desc": desc, "src": src.strip(),
                     "dst": dst.strip(), "owner": own})

    summary = Counter((r["id"], r["sev"], r["owner"]) for r in rows)
    crit = [r for r in rows if r["sev"] == "Critical"]

    out = []
    add = out.append
    add("# prj17 CDC 逐条处置")
    add("")
    add("> 由 `scripts/cdc_disposition.py` 从 `out/impl_cdc.rpt`（`report_cdc -details`）生成，只读解析。")
    add("")
    add("## 1. 汇总（规则 × 严重度 × 归属）")
    add("")
    add("| 规则 | 严重度 | 归属 | 条数 | 处置 |")
    add("|---|---|---|---:|---|")
    for (rid, sev, own), n in sorted(summary.items()):
        add("| %s | %s | %s | %d | %s |" % (rid, sev, own, n, DISPOSITION.get(own, "")))
    add("")
    add("Critical 合计 **%d** 条；其中归属自研 RTL（self_rtl/xpm_cdc/snapshot/xpm_fifo）"
        "**%d** 条，归属 vendor IP **%d** 条。" % (
            len(crit),
            sum(1 for r in crit if r["owner"] in ("self_rtl", "xpm_cdc", "snapshot", "xpm_fifo")),
            sum(1 for r in crit if r["owner"] in ("aurora", "mig", "microblaze", "vio"))))
    add("")
    add("## 2. Critical 明细")
    add("")
    add("| # | 规则 | 归属 | 源 | 宿 |")
    add("|---:|---|---|---|---|")
    for i, r in enumerate(crit, 1):
        add("| %d | %s | %s | `%s` | `%s` |" % (i, r["id"], r["owner"], r["src"], r["dst"]))
    add("")
    add("## 3. 归属说明")
    add("")
    for k in ("aurora", "mig", "microblaze", "vio", "xpm_fifo", "xpm_cdc", "snapshot", "self_rtl", "unknown"):
        add("- **%s**：%s" % (k, DISPOSITION[k]))

    with open(DST, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(out) + "\n")

    print("WROTE %s" % DST)
    print("rows=%d critical=%d" % (len(rows), len(crit)))
    for (rid, sev, own), n in sorted(summary.items()):
        if sev == "Critical":
            print("  %s %s %-12s %d" % (rid, sev, own, n))
    return 0


if __name__ == "__main__":
    sys.exit(main())
