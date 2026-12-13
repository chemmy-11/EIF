# PC1 独立复算 · rx_ipv4 T1–T4（不经 PC2，用 PC1 本机 xsim 重跑）

**目的**：把「PC2 报告 TB 通过」升级为「PC1 独立复算通过」——本次会话中 PC1 已有三处
自判失误（`tvalid` 漏 `tready`、`outlet` 的 `link_up` 误判为三路 AND、R2 的 `!link_c` 触发条件错），
故凡进入验收记录的仿真结论一律不再采信转述。

## 环境

| 项 | 值 |
| --- | --- |
| 工具 | Vivado **2023.1** xsim（SW Build 3865809，IP Build 3864474） |
| 执行机 | PC1 本机，`D:\FPGA\.tmp\as12_20261213\simport\{orig,fixed}` |
| 前置 | 已 `stop_session` 释放唯一 Vivado 会话，全机无其它 vivado 进程（全局串行纪律） |

## 被测件（均按 SHA-256 核对）

| 角色 | 文件 | 字节 | SHA-256 |
| --- | --- | ---: | --- |
| 原模块 | `rx_ipv4.sv`（r3 kit 源码） | 3090 | `bfef3ba38602e17cf2cd0674cb6fbf5ef5fde3b174b09bb6b348962e9da26b47` |
| 修复件 | `rx_ipv4_fixed.sv` | 3835 | `910f72cf4945e124d3fb9bfdeb2e00d2ffee941877566c45136585951ac5ea98` |
| TB | `tb_rx_ipv4.sv` | 4458 | `1e77ab168f69f553551f5635639e1690362866bfbfad5bea81ac6db1400b0919` |

> 原模块哈希 PC2 公布为 `fef3ba38…`（63 位），实为 `bfef3ba3…` 少打一位前缀，**同一件**。

## 编译与运行

```text
原模块   : xvlog rx_ipv4.sv tb_rx_ipv4.sv
           xelab tb_rx_ipv4 -s orig_sim
           xsim orig_sim -R
修复件   : xvlog -d FIXED rx_ipv4_fixed.sv tb_rx_ipv4.sv
           xelab tb_rx_ipv4 -s fixed_sim
           xsim fixed_sim -R
```

## 结果（PC1 实测）

| 用例 | 原模块 | 修复件 |
| --- | --- | --- |
| T1 干净 252 B 帧 | `T1 PASS clean frame accepted` | `T1 PASS clean frame accepted` |
| **T2 先 1 拍杂散 valid 再发干净帧** | **`T2 PASS stray-beat case: accepts+0 (want 0)`** | **`T2 PASS stray-beat case: accepts+1 (want 1)`** |
| T3 TLAST 自愈 | `T3 PASS self-heal accepted` | `T3 PASS self-heal accepted` |
| T4 两帧背靠背无间隙 | `T4 PASS back-to-back frames accepted` | `T4 PASS back-to-back frames accepted` |
| 汇总 | `TB_RX_IPV4 errors=0 rejected=1 accepts=4` | `TB_RX_IPV4 errors=0 rejected=0 accepts=5` |
| 终判 | **`TB_RX_IPV4: PASS`** | **`TB_RX_IPV4: PASS`** |

两次 `xsim` 退出码均为 0，`$finish` 于 1,299,200 ps。

⇒ **与 PC2 报告逐项一致**，D5 机制与修复效果均由 PC1 独立复现。

## 记录口径（沿用 PC2 的正确表述）

T4 在**原件上也是 PASS**（`rx_ipv4.sv:63-64` 的 TLAST 分支本就复位 `beat/good`），
因此 **T4 是「修复未把满速流改坏」的不回归证据，不是「修复必要性」的证据**；
区分点只有 T2（原件 `accepts+0` / 修复件 `accepts+1`）。

## 本次复算不能证明什么

- 只覆盖单模块 `rx_ipv4`（`TARGET=0`），**不覆盖** `relay17_top` 三实例级联、CDC、DDR 通路；
- 不覆盖 C 侧 keep 层（候选 (b) 仍未被排除，`l2_ila` 无 `c_rx_tkeep` 探针）；
- 不构成 P0 / A-S1 / A-S2 任何一项的通过依据。

## 原始日志

`pc1_repro/` 下 6 件：`orig_{xvlog,xelab,xsim}.log`、`fixed_{xvlog,xelab,xsim}.log`。
