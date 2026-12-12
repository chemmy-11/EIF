#!/usr/bin/env python3
"""更新 PR #29：正文改为交付完成版，并尝试从 draft 转 ready。"""
import json
import urllib.error
import urllib.request

REPO = "chemmy-11/EIF"
PR = 29
TOKEN_FILE = r"C:\Users\ljh\.dsh\secrets\github_token"

BODY = """prj17 / A-S3 / PC2 侧物理板 A（逻辑中继 G2）交付。

## 基线
- EIF `9dc12146`（issue #28 固定版本）；S0 `S0-v2-rc1 / S0C1`（GSnFPipe `e8c38b48`）；冻结向量 `110265b3`
- 分支 `ljh888666/EIF : prj17-as3-pc2-20261212`，父提交固定为上游 `9dc12146`，故 PR 只含新增 `prj/project_17`

## 判据状态
| 项 | 状态 | 证据 |
|---|---|---|
| R1 工程实现 | **PASS** | 后布线 `WNS=+0.005 / TNS=0.000 / WHS=+0.024 / THS=0.000`，失败端点 0；`The design met the timing requirement`；`write_bitstream Complete`；bitgen 前 DRC 0 Error |
| R2 MIG+DDR 模型集成 | **PASS（三段）** | `docs/evidence/r2_mig_example_sim.log`（例程 `TEST PASSED`）、`r2_mig_axi_probe.log`（我方引擎↔真实 MIG 的 AXI 事务）、`r2r3r4_tb_relay17_xsim.log`（21/21 逐字节） |
| R3 端口容量/路由隔离 | **PASS** | 128 槽满后第 129 帧被拒不覆盖；SFPC→GE1 出口期间 DDR 写计数不变 |
| R4 门控与控制 | **PASS** | 末窗预算不足不放行；关门驻留/开窗逐字节；SLVERR 不发布描述符且槽归还 |
| R5 套件 | **PASS** | 28 文件逐文件 SHA-256 一致；bit/LTX/XSA/ELF 同一次构建链 |
| R6 上板 | `BLOCKED(无硬件窗口)` | — |

## 本轮修掉的设计缺陷
1. G2 门控 `frame_ready` 取自输出 FIFO → 与读引擎许可互锁死锁（改 `desc_avail` 跨域）
2. 写引擎帧首拍因 `have_slot` 未置位被丢弃（长度对、内容错位）→ 组合条件 `acc_we`
3. GE1 RX `rx_sop` 晚一拍导致 `relay3_rx_buf` 丢帧（按 prj15 `rx_in_frame` 写法）
4. `c0_ddr4_dm_dbi_n` 缺 IOSTANDARD（NSTD-1 阻塞出流）
5. `uart_rxd` 与 DDR4 校准 BITSLICE 冲突（PDRC-203 阻塞 bitgen）
6. ui_clk→init_clk 未同步状态位（首轮 WNS −0.099 的根因）
7. `cfg_*` 配置总线跨域 165 条 CDC-1 → `xpm_cdc_array_single`
8. `%TEMP%` 残渣导致 MIG PHY 重建失败（`[Mig 66-119]/[Opt 31-306]`）

## 未闭合（如实记录）
「我方引擎 → 真实 MIG → 器件模型 → 读回」的单 TB 闭环未做；`tb_mig_path` 的 DDR4 引脚未接器件模型，
读回必然为 0（TB 侧缺口，非引擎缺陷）。复现配方见 `docs/evidence/README.md`。

## 复跑入口
`create_project.tcl` → `build_all.tcl` → `run_sim.tcl` → `run_mig_sim.tcl` → `run_mig_example_sim.tcl` → `build_sw.tcl`
（标记行：`CREATE_PROJECT_TCL_OK` / `SYNTH_OK` / `IMPL_OK` / `BIT_OK` / `TB_RESULT: PASS` / `TEST PASSED` / `SW_OK`）
"""


def token():
    with open(TOKEN_FILE, "r", encoding="utf-8") as f:
        return f.read().strip()


def api(method, path, payload, tok, api_ver="2022-11-28"):
    req = urllib.request.Request("https://api.github.com" + path,
                                 data=json.dumps(payload).encode("utf-8"), method=method)
    req.add_header("Authorization", "Bearer " + tok)
    req.add_header("Accept", "application/vnd.github+json")
    req.add_header("X-GitHub-Api-Version", api_ver)
    req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=90) as r:
            return json.loads(r.read().decode("utf-8") or "{}")
    except urllib.error.HTTPError as e:
        print("HTTP %s %s" % (e.code, e.read().decode("utf-8", "replace")[:240]))
        return None


def main():
    tok = token()
    r = api("PATCH", "/repos/%s/pulls/%d" % (REPO, PR), {"body": BODY}, tok)
    print("BODY_UPDATED %s draft=%s" % (bool(r), r.get("draft") if r else "?"))

    # REST 的 draft 字段在新版本可写；失败则退到 GraphQL mutation
    r = api("PATCH", "/repos/%s/pulls/%d" % (REPO, PR), {"draft": False}, tok)
    if r is not None and r.get("draft") is False:
        print("PR_READY ok")
        return
    # GraphQL
    import urllib.request as ur
    q = {"query": "mutation($id:ID!){markPullRequestReadyForReview(input:{pullRequestId:$id}){pullRequest{draft}}}",
         "variables": {"id": "PR_kwDOTvtwLM8AAAABWHM2xg"}}
    req = ur.Request("https://api.github.com/graphql", data=json.dumps(q).encode("utf-8"), method="POST")
    req.add_header("Authorization", "Bearer " + tok)
    req.add_header("Content-Type", "application/json")
    try:
        with ur.urlopen(req, timeout=90) as resp:
            out = json.loads(resp.read().decode("utf-8"))
        print("GRAPHQL %s" % json.dumps(out)[:200])
    except urllib.error.HTTPError as e:
        print("GRAPHQL_FAIL %s %s" % (e.code, e.read().decode("utf-8", "replace")[:200]))


if __name__ == "__main__":
    main()
