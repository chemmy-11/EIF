#!/usr/bin/env python3
"""collect_r1.py -- 从 R1 报告集抽取关键数字，生成 docs/R1_EVIDENCE.md

只读 out/ 下的 Vivado 报告，不启动 Vivado。缺文件时显式写 MISSING，不猜。
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "out")
DOCS = os.path.join(ROOT, "docs")

REPORTS = {
    "timing_max": "impl_timing_summary_routed.rpt",
    "timing_min": "impl_timing_summary_hold.rpt",
    "pulse": "impl_pulse_width.rpt",
    "cdc": "impl_cdc.rpt",
    "drc": "impl_drc.rpt",
    "util": "impl_utilization_placed.rpt",
    "io": "impl_io.rpt",
    "clocks": "impl_clocks.rpt",
    "check_timing": "impl_check_timing.rpt",
    "clock_interaction": "impl_clock_interaction.rpt",
}


def read(name):
    p = os.path.join(OUT, REPORTS[name])
    if not os.path.exists(p):
        return None
    with open(p, "r", encoding="utf-8", errors="replace") as f:
        return f.read()


def timing_row(text, key):
    """Design Timing Summary 里 key(ns) 表头后那条数值行。"""
    if text is None:
        return None
    lines = text.splitlines()
    for i, ln in enumerate(lines):
        if key + "(ns)" in ln and "Failing Endpoints" in ln:
            for j in range(i + 1, min(i + 4, len(lines))):
                body = lines[j].strip().lstrip("|").strip()
                if re.match(r"^-?[\d.]", body):
                    return body.split()
    return None


def first(patterns, text, default="MISSING"):
    if text is None:
        return default
    for pat in patterns:
        m = re.search(pat, text)
        if m:
            return m.group(1).strip()
    return default


def count(pattern, text):
    if text is None:
        return "MISSING"
    return len(re.findall(pattern, text))


def main():
    tmax = read("timing_max")
    tmin = read("timing_min")
    pulse = read("pulse")
    cdc = read("cdc")
    drc = read("drc")
    util = read("util")
    io = read("io")
    clocks = read("clocks")
    chk = read("check_timing")

    lines = []
    add = lines.append
    add("# prj17 R1 证据（自动汇总）")
    add("")
    add("> 由 `scripts/collect_r1.py` 从 `out/` 下的 Vivado 报告抽取，未启 Vivado。")
    add("> 缺报告时写 `MISSING`，不补数、不猜测。")
    add("")
    add("## 1. 后布线时序（setup / hold / pulse width）")
    add("")
    add("| 项 | 值 | 来源 |")
    add("|---|---|---|")
    row_max = timing_row(tmax, "WNS") or []
    row_min = timing_row(tmin, "WHS") or []
    row_pw = timing_row(pulse, "WPWS") or []
    add("| Setup WNS (ns) | %s | `out/impl_timing_summary_routed.rpt` |" % (row_max[0] if row_max else "MISSING"))
    add("| Setup TNS (ns) | %s | 同上 |" % (row_max[1] if len(row_max) > 1 else "MISSING"))
    add("| Setup 失败端点 | %s | 同上 |" % (row_max[2] if len(row_max) > 2 else "MISSING"))
    add("| Hold WHS (ns) | %s | `out/impl_timing_summary_hold.rpt` |" % (row_min[0] if row_min else "MISSING"))
    add("| Hold 失败端点 | %s | 同上 |" % (row_min[2] if len(row_min) > 2 else "MISSING"))
    add("| 脉宽 WPWS (ns) | %s | `out/impl_pulse_width.rpt` |" % (row_pw[0] if row_pw else "MISSING"))
    add("")

    add("## 2. CDC")
    add("")
    add("| 项 | 值 |")
    add("|---|---|")
    rows = []
    if cdc:
        for ln in cdc.splitlines():
            m = re.match(r"^(CDC-\d+)\s+(Critical|Warning|Info)\s+(\d+)\s+(.+?)\s*$", ln)
            if m:
                rows.append(m.groups())
    add("| 规则 | 严重度 | 计数 | 说明 |")
    add("|---|---|---|---|")
    for rid, sev, n, desc in rows:
        add("| %s | %s | %s | %s |" % (rid, sev, n, desc))
    if not rows:
        add("| MISSING | - | - | - |")
    add("")
    # 按"是否落在自研 RTL"分类：自研模块名集合
    mine = ("u_gate", "u_ddr_wr", "u_ddr_rd", "u_pool", "u_ctrl", "u_snap", "u_desc",
            "relay17_", "u_vio_")
    detail = []
    if cdc:
        for ln in cdc.splitlines():
            parts = ln.split()
            if len(parts) >= 3 and parts[0].isdigit() and parts[1].startswith("CDC-"):
                hits = sum(1 for k in mine if k in ln)
                detail.append((parts[1], hits))
    own = sum(1 for _, h in detail if h)
    add("")
    add("明细行合计 %d 条，其中源/宿落在自研 RTL（u_gate/u_ddr_*/u_pool/u_ctrl/u_snap/u_desc）的 %d 条。"
        % (len(detail), own))
    add("")
    add("报告头：")
    add("")
    add("```text")
    if cdc:
        add("\n".join(cdc.splitlines()[:6]))
    else:
        add("MISSING")
    add("```")
    add("")

    add("## 3. DRC")
    add("")
    add("| 规则 | 计数 |")
    add("|---|---|")
    if drc:
        for m in re.finditer(r"\|\s*([A-Z]+-\d+)\s*\|\s*(Critical Warning|Warning|Advisory|Error)\s*\|", drc):
            add("| %s (%s) | 1 |" % (m.group(1), m.group(2)))
    else:
        add("| MISSING | - |")
    add("")

    add("## 4. 资源与 IO")
    add("")
    add("```text")
    if util:
        keep = []
        for ln in util.splitlines():
            if re.match(r"^\|\s*(Slice LUTs|Slice Registers|Block RAM Tile|DSPs|Bonded IOB|BUFGCTRL)", ln):
                keep.append(ln.strip())
        add("\n".join(keep) if keep else "MISSING")
    else:
        add("MISSING")
    add("```")
    add("")
    add("IO 报告：%s" % ("`out/impl_io.rpt`（见原文件逐脚）" if io else "MISSING"))
    add("")

    add("## 5. 时钟（含 ui_clk 实测频率）")
    add("")
    add("```text")
    if clocks:
        keep = [ln.strip() for ln in clocks.splitlines()
                if re.search(r"(mmcm_clkout|init_clk|gt_refclk|eth_rxc|clk_a|clk_b|clk_c)", ln)]
        add("\n".join(keep[:20]) if keep else clocks.splitlines()[0].strip())
    else:
        add("MISSING")
    add("```")
    add("")

    add("## 6. check_timing（未约束路径）")
    add("")
    add("```text")
    if chk:
        keep = [ln.strip() for ln in chk.splitlines()
                if re.search(r"(no_clock|unconstrained|No clock|There are \d+)", ln)]
        add("\n".join(keep[:15]) if keep else "(无未约束项关键词命中，见原文件)")
    else:
        add("MISSING")
    add("```")

    os.makedirs(DOCS, exist_ok=True)
    dst = os.path.join(DOCS, "R1_EVIDENCE.md")
    with open(dst, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(lines) + "\n")
    print("WROTE %s" % dst)
    print("\n".join(lines[:24]))
    return 0


if __name__ == "__main__":
    sys.exit(main())
