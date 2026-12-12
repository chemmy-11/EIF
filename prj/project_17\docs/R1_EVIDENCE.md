# prj17 R1 证据（自动汇总）

> 由 `scripts/collect_r1.py` 从 `out/` 下的 Vivado 报告抽取，未启 Vivado。
> 缺报告时写 `MISSING`，不补数、不猜测。

## 1. 后布线时序（setup / hold / pulse width）

| 项 | 值 | 来源 |
|---|---|---|
| Setup WNS (ns) | 0.041 | `out/impl_timing_summary_routed.rpt` |
| Setup TNS (ns) | 0.000 | 同上 |
| Setup 失败端点 | 0 | 同上 |
| Hold WHS (ns) | 0.024 | `out/impl_timing_summary_hold.rpt` |
| Hold 失败端点 | 0 | 同上 |
| 脉宽 WPWS (ns) | MISSING | `out/impl_pulse_width.rpt` |

## 2. CDC

| 项 | 值 |
|---|---|
| 规则 | 严重度 | 计数 | 说明 |
|---|---|---|---|
| CDC-1 | Critical | 43 | 1-bit unknown CDC circuitry |
| CDC-3 | Info | 305 | 1-bit synchronized with ASYNC_REG property |
| CDC-6 | Warning | 2 | Multi-bit synchronized with ASYNC_REG property |
| CDC-9 | Info | 15 | Asynchronous reset synchronized with ASYNC_REG property |
| CDC-15 | Warning | 4 | Clock enable controlled CDC structure detected |


明细行合计 369 条，其中源/宿落在自研 RTL（u_gate/u_ddr_*/u_pool/u_ctrl/u_snap/u_desc）的 11 条。

报告头：

```text
Copyright 1986-2022 Xilinx, Inc. All Rights Reserved. Copyright 2022-2023 Advanced Micro Devices, Inc. All Rights Reserved.
--------------------------------------------------------------------------------------------------------------------------------------------------
| Tool Version      : Vivado v.2023.1 (win64) Build 3865809 Sun May  7 15:05:29 MDT 2023
| Date              : Sat Dec 12 15:59:12 2026
| Host              : JLB-PC running 64-bit major release  (build 9200)
| Command           : report_cdc -details -file D:/fpga/as3/eif/prj/project_17/out/impl_cdc.rpt
```

## 3. DRC

| 规则 | 计数 |
|---|---|
| DPIP-2 (Warning) | 1 |
| DPOP-3 (Warning) | 1 |
| DPOP-4 (Warning) | 1 |
| MIG-55 (Warning) | 1 |
| PDCN-1569 (Warning) | 1 |
| REQP-1935 (Warning) | 1 |
| RPBF-7 (Warning) | 1 |
| RTSTAT-10 (Warning) | 1 |

## 4. 资源与 IO

```text
| Block RAM Tile    |   64 |     0 |          0 |      1080 |  5.93 |
| DSPs           |    5 |     0 |          0 |      2760 |  0.18 |
| Bonded IOB       |  144 |   144 |          0 |       520 | 27.69 |
|   BUFGCTRL*          |    1 |     0 |          0 |        96 |  1.04 |
| BUFGCTRL         |     1 |               Clock |
```

IO 报告：`out/impl_io.rpt`（见原文件逐脚）

## 5. 时钟（含 ui_clk 实测频率）

```text
eth_rxc                                                                                     8.000       {0.000 4.000}   P           {eth_rxc}
gt_refclk                                                                                   6.400       {0.000 3.200}   P           {gt_refclk_p}
init_clk                                                                                    10.000      {0.000 5.000}   P           {init_clk_p}
clk_a                                                                                       6.400       {0.000 3.200}   P,G,A       {u_aurora_a/clock_module_i/ultrascale_tx_userclk_1/gen_gtwiz_userclk_tx_main.bufg_gt_usrclk2_inst/O}
clk_b                                                                                       6.400       {0.000 3.200}   P,G,A       {u_aurora_b/clock_module_i/ultrascale_tx_userclk_1/gen_gtwiz_userclk_tx_main.bufg_gt_usrclk2_inst/O}
clk_c                                                                                       6.400       {0.000 3.200}   P,G,A       {u_aurora_c/clock_module_i/ultrascale_tx_userclk_1/gen_gtwiz_userclk_tx_main.bufg_gt_usrclk2_inst/O}
mmcm_clkout0                                                                                3.333       {0.000 1.667}   P,G,A       {u_ddr4/inst/u_ddr4_infrastructure/gen_mmcme3.u_mmcme_adv_inst/CLKOUT0}
mmcm_clkout5                                                                                13.333      {0.000 6.667}   P,G,A       {u_ddr4/inst/u_ddr4_infrastructure/gen_mmcme3.u_mmcme_adv_inst/CLKOUT5}
mmcm_clkout6                                                                                6.667       {0.000 3.333}   P,G,A       {u_ddr4/inst/u_ddr4_infrastructure/gen_mmcme3.u_mmcme_adv_inst/CLKOUT6}
Master Clock        : eth_rxc
Master Clock        : gt_refclk
Master Clock        : gt_refclk
Master Clock        : eth_rxc
Generated Clock     : clk_a
Generated Clock     : clk_b
Generated Clock     : clk_c
Generated Clock     : mmcm_clkout0
Master Clock        : init_clk
Generated Clock     : mmcm_clkout5
Master Clock        : init_clk
```

## 6. check_timing（未约束路径）

```text
1. checking no_clock (0)
4. checking unconstrained_internal_endpoints (0)
1. checking no_clock (0)
There are 0 register/latch pins with no clock.
There are 0 register/latch pins with constant_clock.
There are 0 register/latch pins which need pulse_width check
4. checking unconstrained_internal_endpoints (0)
There are 0 pins that are not constrained for maximum delay.
There are 0 pins that are not constrained for maximum delay due to constant clock.
There are 3 ports with no output delay but user has a false path constraint (MEDIUM)
There are 0 register/latch pins with multiple clocks.
There are 0 generated clocks that are not connected to a clock source.
There are 0 combinational loops in the design.
There are 0 input ports with partial input delay specified.
There are 0 ports with partial output delay specified.
```
