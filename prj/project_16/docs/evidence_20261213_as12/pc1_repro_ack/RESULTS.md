# PC1 独立复算 · ack_path T1–T4 + N1/N2（不经 PC2，用 PC1 本机 xsim 重跑）

**目的**：同 `pc1_repro/RESULTS.md`——凡进入验收记录的仿真结论一律不采信转述。
本项是 R3 的回归证据：`prj16/ack_path.sv` 与 prj17 的 `rx_ipv4` 属**同一缺陷族**（D5），
但其终止判据语义不同，修复不能照抄，故必须有独立用例证明改对了、且没把门禁改坏。

## 环境

| 项 | 值 |
| --- | --- |
| 工具 | Vivado **2023.1** xsim |
| 执行机 | PC1 本机，`D:\FPGA\.tmp\as12_20261213\ackfix\{orig,fixed}` |
| 前置 | 全机无其它 vivado 进程（全局串行纪律） |

## 被测件与依赖（均按 SHA-256 核对）

| 角色 | 文件 | 字节 | SHA-256 |
| --- | --- | ---: | --- |
| 原模块 | `ack_path.sv`（prj16 r3 源码） | 3691 | `7afd7b626633033d028616f92bb4445755c12802a8701867254048b5a83f793e` |
| 修复件 | `ack_path_fixed.sv` | 4467 | `87eb974ebd664ffda63df17c6fc7fb837c301381c4382b0fef0d78bdb502eee3` |
| TB | `tb_ack_path.sv` | 5663 | `3544ae348f9620f22716e2f62f4ed88af0ef965882cc2775fc8391f44b33ce7d` |
| 依赖 | `frame_slots.sv` | 3202 | `cccf24ecd2d4beba5eee87ace17568485c6279c07f9726e49def162b9f4abcda` |
| 依赖 | `relay3_rewrap.v` | 3806 | `648a47b000608ace1729acf087f057a303468da8b7412ed5a1bdd75ae736ef01` |

> `relay3_rewrap.v` 用**构建树版本**（3806 B / CRLF）。仓库内副本为 3709 B / LF
> （`4f8e8ecc…`），二者经归一化后**内容完全一致**（97 行 × 1 B 行尾差 = 97 B），非 RTL 陈旧。

## 编译配方（必须按此顺序，否则卡在 XPM）

```text
set V=D:\Xilinx\Vivado\2023.1

:: 1) XPM 独立库（frame_slots 用到 xpm_cdc_async_rst / xpm_cdc_gray / xpm_fifo_async）
xvlog -sv -work xpm %V%\data\ip\xpm\xpm_cdc\hdl\xpm_cdc.sv ^
                  %V%\data\ip\xpm\xpm_fifo\hdl\xpm_fifo.sv ^
                  %V%\data\ip\xpm\xpm_memory\hdl\xpm_memory.sv

:: 2) 设计 + TB + glbl（glbl 必须一起 elaborate）
::    原件  : xvlog -sv ack_path.sv       frame_slots.sv relay3_rewrap.v tb_ack_path.sv %V%\data\verilog\src\glbl.v
::    修复件: xvlog -sv -d FIXED ack_path_fixed.sv frame_slots.sv relay3_rewrap.v tb_ack_path.sv %V%\data\verilog\src\glbl.v
xelab -debug typical glbl tb_ack_path -s simack -L xpm
xsim simack -runall
```

**必踩坑（PC2 首先发现，已实测确认）**：`xpm_fifo_async` 复位后拉 `wr_rst_busy`，
此期间 `slot_ready=0`，任何帧都会被判 reject。TB 里的 `wait_ready`（等 `dut.slot_ready`）
必须在每个用例前调用，否则出现「T1 也 FAIL」的假阳性。

## 结果（PC1 实测）

| 用例 | 原模块 | 修复件 |
| --- | --- | --- |
| T1 clean80B | `PASS accepts+1 rejects+0` | `PASS accepts+1 rejects+0` |
| **T2 stray-beat** | **`PASS accepts+0 rejects+1`**（D5 复现） | **`PASS accepts+1 rejects+0`**（D5 消失） |
| T3 self-heal | `PASS accepts+1 rejects+0` | `PASS accepts+1 rejects+0` |
| T4 back-to-back | `PASS accepts+2 rejects+0` | `PASS accepts+2 rejects+0` |
| **N1 half-tail**（末拍 keep=0xF0） | `PASS accepts+0 rejects+1` | **`PASS accepts+0 rejects+1`** |
| **N2 nine-beats**（仅 9 拍/72 B） | `PASS accepts+0 rejects+1` | **`PASS accepts+0 rejects+1`** |
| 汇总 | `errors=0 accepted=4 rejected=3 overflow=0` | `errors=0 accepted=5 rejected=2 overflow=0` |
| 终判 | **`TB_ACK_PATH: PASS`** | **`TB_ACK_PATH: PASS`** |

两次 `xsim` 退出码 0，`$finish` 于 1,107,200 ps。

⇒ **与 PC2 报告逐项一致。**

## 结论与边界

- **N1/N2 在修复件上仍 reject** ⇒ `valid_ack = good_eff && beat_eff==9 && bytes==8 && link_up`
  的终止判据**未被 SOP 复位破坏**。这是 R3 的核心风险点，现已由 PC1 独立排除。
- 修复件把 `beat_ok` 的 `case` 与 `valid_ack` **两处**都改为 `beat_eff`/`good_eff`，
  与 PC1 在评审中提出的更正一致（若只改 `case`，末拍恰为帧首的短帧会误判）。

**不能证明**：单模块级（`TARGET` 无关，`mac_ready` 恒 1），不覆盖 `source_top` 级联、
真实 MAC egress 时序、CDC、DDR 通路；不构成任何用例的通过依据。

## 原始日志

`pc1_repro_ack/` 下 6 件：`orig_{xvlog,xelab,xsim}.log`、`fixed_{xvlog,xelab,xsim}.log`。
