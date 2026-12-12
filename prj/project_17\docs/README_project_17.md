# prj17 — PC2 侧物理板 A（逻辑中继板 B / G2）

> 对应 EIF issue [#28](https://github.com/chemmy-11/EIF/issues/28)；任务书
> `docs/操作文档/任务书_cross_AS3_PC2物理板A中继构建_2026-12-11.md`（EIF `9dc12146`）。

## 1. 基线（可复现输入）

| 项 | 值 | 说明 |
|---|---|---|
| EIF 源码 | `9dc12146ef37a2c59b617f899736691021096d2b`（master HEAD，2026-12-11T14:35:51Z） | 本工程从该提交的 tarball 解包的 ASCII 路径工作副本建立（本机无 git CLI，见 §7） |
| S0 接口候选 | GSnFPipe-FPGA-PP `e8c38b4812712789a7d74bd81fc0cf5d81fd9513`（S0-v2-rc1 / S0C1） | `docs/freeze/s0_v2_candidate_20261211.md` |
| 冻结向量 | 同上仓 `110265b335030fcbd3c9574a1f551858b16c9f6d` | `results/raw/.../j0/test_vectors`，380 报文；离线校验见 §5 |
| 器件 / 工具 | `xcku060-ffva1156-2-i` / Vivado 2023.1（Tcl 8.5.14） | |
| 板级事实 | A-S0 固定接线 + prj15 `xdc/relay3_board.xdc` + prj10 DDR4 引脚段 | 见 `xdc/relay17_board.xdc` 文件头逐组出处 |

## 2. 目录

```
prj/project_17/
├── rtl/                 设计 RTL（relay17_* 新写；common/ 复用 prj15 板证件）
├── ip/                  3×Aurora XCI（prj15）+ ddr4_0 XCI（prj10）
├── xdc/relay17_board.xdc 引脚/时钟/IO 延迟（DDR4 107 脚 + GE1 + UART + 三光口）
├── scripts/             create_project / create_bd_prj17 / build_synth / build_impl / elab_check
├── docs/                DESIGN（设计规格）+ PROVENANCE（逐文件来源与 SHA-256）+ 本文件
├── sim/                 集成仿真 TB（R2/R3/R4 用）
├── fw/                  MicroBlaze 固件（S0C1 命令集）
├── ref/                 仅参考、不进构建的 prj15 模块
└── out/                 构建产物与报告（gitignore）
```

## 3. 数据流（详见 `docs/DESIGN_prj17_2026-12-11.md`）

```
正向：SFPA RX → 异步FIFO → DDR4 帧槽(写引擎) → 描述符FIFO → G2门控读引擎
      → 异步FIFO → SFPB TX →（外部 L2 光纤）→ SFPC RX → 出口FIFO → GE1 TX
反向：PC2 → GE1 RX → IPv4提取 → 打包 → 异步FIFO → SFPC TX →（L2）→ SFPB RX
      → 异步FIFO → SFPA TX →（L1）→ 源板
```

`SFPC RX → GE1` 与 DDR 写引擎之间**无任何连接**（R3 结构隔离判据）。

## 4. 复跑入口

```text
# 1) 建工程（含 IP 生成与 MicroBlaze BD；幂等）
vivado -mode batch -source <prj17>/scripts/create_project.tcl

# 2) RTL 详细检查（分钟级，先于综合）
vivado -mode batch -source <prj17>/scripts/elab_check.tcl

# 3) 综合
vivado -mode batch -source <prj17>/scripts/build_synth.tcl

# 4) 实现 + 出流 + R1 签核报告
vivado -mode batch -source <prj17>/scripts/build_impl.tcl
```

所有脚本自带标记行（`CREATE_PROJECT_TCL_OK` / `ELAB_OK` / `SYNTH_OK` / `IMPL_OK` /
`BIT_OK` / `TIMING:`），判成败按标记行而不是退出码。

## 5. 离线自验入口

- 冻结向量与官方判据脚本（无 git 时的垫片方案）在 `pc2/`（本仓外）与
  `D:\fpga\.tmp\s0\`：`git_archive_shim.py` + `check_s0_candidate.py` 已实测
  `EXIT=0`，输出与 A 组 `a_offline.json` **逐字节一致**。
- 本工程接口级自验（R3/R4）使用同一份冻结向量注入。

## 6. R1–R6 状态

| 项 | 状态 | 证据位置 |
|---|---|---|
| R1 工程实现 | 进行中 | `out/impl_timing_summary_routed.rpt` 等 |
| R2 DDR 路径 | 待做 | `sim/` |
| R3 端口与容量 | 待做 | `sim/` + 报告 |
| R4 门控与控制 | 待做 | `fw/` + `sim/` |
| R5 套件复核 | 待做 | kit 打包 |
| R6 上板本端自验 | `BLOCKED(无硬件窗口)` | 现场 |

## 7. 已知偏离与说明

1. **无 git CLI**：本机 `git` 不在 PATH（`shutil.which('git') → None`）。任务书要求的
   "独立分支 + worktree" 以**固定提交 tarball 的 ASCII 路径工作副本**等价实现；
   源码 SHA 登记为上述 `9dc12146`，提交回 EIF 需经 GitHub API（后续步骤）。
2. **Aurora 走 XCI 复制 + `import_ip`**：本仓不存在 Aurora 的 `create_ip` 原文
   （prj15/prj13 均为 import 板证 XCI），故不重造 IP 参数。
3. **DDR4 MIG 生成期改 `CONFIG.System_Clock No_Buffer`**：顶层已有 init_clk 的
   IBUFDS，再让 MIG 自带 IBUFDS 会构成双输入缓冲（prj13 `create_project.tcl:33-34` 同法，
   该覆盖已随 prj13 位流上板）。
4. **AXI 宽度**：MIG 为 512-bit / 32-bit 地址 / ID=4 / narrow_burst=false
   （`ddr4_0.veo` 实测）。写引擎用 **每个 64 B 字一条 AWLEN=0 突发**，规避 prj4 实测的
   AXI4 跨 4 KB 边界错帧（`mig_verify_top.v:59-62`）。
5. **GE1 IDELAY**：prj15 RTL 默认 1250 ps，但出件位流由 `finish_routed.tcl` 改写为
   **1150 ps**（板测件）。prj17 采用 **1150 ps**（与板测位流一致），并在 R1 报告里登记。
6. **UART 与 DDR 校准共享 BITSLICE**：`uart_rxd`(AE33) 落在 DDR4 校准字节组
   （prj13 实测 `[DRC PDRC-203]`），XDC 已加
   `UNAVAILABLE_DURING_CALIBRATION TRUE`；固件必须容忍上电早期串口丢字节。
