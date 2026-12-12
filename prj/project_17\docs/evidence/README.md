# prj17 证据日志（随分支入库，便于审计与复核）

| 文件 | 来源 | 关键行 |
|---|---|---|
| `r2_mig_example_sim.log` | `scripts/run_mig_example_sim.tcl`，MIG 自带例程（真实 PHY + 控制器 + DDR4 器件模型） | `TEST PASSED` |
| `r2_mig_axi_probe.log` | `scripts/run_mig_sim.tcl` → `sim/tb_mig_path.v`，我方引擎 ↔ 真实 MIG 的 AXI 事务探针 | `WBEAT0 addr=00000000 strb=ffffffffffffffff data_lo=0e0d0c0b0a090807`；`ARBEAT0 addr=00000000 len=3 size=6 burst=1`；`RBEAT0 data_lo=0000000000000000` |
| `r2r3r4_tb_relay17_xsim.log` | `scripts/run_sim.tcl` → `sim/tb_relay17.v`，R2/R3/R4 离线核心（行为级 AXI4 从机） | `TB_RESULT: PASS`（21/21） |

## 三份日志怎么一起看（R2 的三段判据）

1. **模型能不能跑**：`r2_mig_example_sim.log` 的 `TEST PASSED` —— 2023.1 生成的 MIG 仿真模型
   配 DDR4 器件模型，在同一 part、同一 MIG 配置下完成真实写/读往返并通过例程自带流量发生器自检。
2. **我方引擎给 MIG 的事务对不对**：`r2_mig_axi_probe.log` —— 写拍地址 0、`strobe` 全 1、
   数据图样正确、单拍 burst 的 `wlast` 已置；读请求地址 0、`len=3`、`size=6`、`burst=INCR`，
   与写地址一致；描述符 256 B、槽回收正确。
   该 TB 的 DDR4 引脚**未接器件模型**，故 `RBEAT0` 必然为 0 —— 属 TB 侧缺口，不是引擎缺陷。
3. **引擎自身逐字节**：`r2r3r4_tb_relay17_xsim.log` —— 21/21 PASS，含"开窗后整帧逐字节一致"。

## 仍未闭合（如实记录）

「我方引擎 → 真实 MIG → 器件模型 → 读回」的单 TB 闭环未做。复现配方：
把 `D:/vavido/Vivado/2023.1/data/ip/xilinx/ddr4_v2_2/data/dlib/ultrascale/ddr4_sdram/tb/`
下的 `arch_package.sv`、`proj_package.sv`、`interface.sv`、`ddr4_model.sv` 加入 sim_1 fileset；
`tb_mig_path` 改 `.sv` 并 `import arch_package::*`；按 MIG 例程
`imports/sim_tb_top.sv` 的 `DDR4_if` + `short`/`tran` 写法把 `c0_ddr4_dq/dqs/dm` 双向接上；
`xelab` 带 `-sv`。

## 其余证据在哪

- R1 数字汇总：`docs/R1_EVIDENCE.md`（由 `scripts/collect_r1.py` 从 `out/impl_*.rpt` 抽取）
- 套件逐文件哈希：Release 里 ZIP 内的 `SHA256SUMS.txt`，复验脚本 `scripts/verify_kit.ps1`
- 设计/进度/回填草稿：`docs/DESIGN_prj17_*.md`、`docs/PROGRESS_prj17_*.md`、`docs/ISSUE28_REPORT_DRAFT.md`
