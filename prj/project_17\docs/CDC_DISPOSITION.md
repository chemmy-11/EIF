# prj17 CDC 逐条处置

> 由 `scripts/cdc_disposition.py` 从 `out/impl_cdc.rpt`（`report_cdc -details`）生成，只读解析。

## 1. 汇总（规则 × 严重度 × 归属）

| 规则 | 严重度 | 归属 | 条数 | 处置 |
|---|---|---|---:|---|
| CDC-1 | Critical | aurora | 3 | vendor IP（Aurora 64b66b）内部复位/时钟桥，XCI 原样使用，不在本设计修改范围；结构为厂商 XPM/专用逻辑 |
| CDC-1 | Critical | mig | 8 | vendor IP（MIG DDR4 PHY/控制器）内部，XCI 原样使用；结构为厂商校准/PHY 逻辑 |
| CDC-1 | Critical | xpm_fifo | 32 | 本设计实例化的 XPM 异步 FIFO：格雷指针 + 4 级同步，属 CDC 合法形式之一 |
| CDC-15 | Warning | unknown | 4 | 未能归类，需人工复核 |
| CDC-3 | Info | aurora | 84 | vendor IP（Aurora 64b66b）内部复位/时钟桥，XCI 原样使用，不在本设计修改范围；结构为厂商 XPM/专用逻辑 |
| CDC-3 | Info | microblaze | 10 | vendor IP（MicroBlaze/LMB/调试/中断）内部，BD 原样生成；结构为厂商复位同步器 |
| CDC-3 | Info | mig | 170 | vendor IP（MIG DDR4 PHY/控制器）内部，XCI 原样使用；结构为厂商校准/PHY 逻辑 |
| CDC-3 | Info | snapshot | 10 | 本设计的 xpm_cdc_handshake 快照桥：4 相握手，数据稳定后传 |
| CDC-3 | Info | unknown | 14 | 未能归类，需人工复核 |
| CDC-3 | Info | xpm_cdc | 7 | 本设计的 XPM_CDC 宏（single/array_single/handshake）：带 ASYNC_REG 与 scoped 约束 |
| CDC-3 | Info | xpm_fifo | 10 | 本设计实例化的 XPM 异步 FIFO：格雷指针 + 4 级同步，属 CDC 合法形式之一 |
| CDC-6 | Warning | xpm_cdc | 2 | 本设计的 XPM_CDC 宏（single/array_single/handshake）：带 ASYNC_REG 与 scoped 约束 |
| CDC-9 | Info | aurora | 12 | vendor IP（Aurora 64b66b）内部复位/时钟桥，XCI 原样使用，不在本设计修改范围；结构为厂商 XPM/专用逻辑 |
| CDC-9 | Info | mig | 1 | vendor IP（MIG DDR4 PHY/控制器）内部，XCI 原样使用；结构为厂商校准/PHY 逻辑 |
| CDC-9 | Info | unknown | 2 | 未能归类，需人工复核 |

Critical 合计 **43** 条；其中归属自研 RTL（self_rtl/xpm_cdc/snapshot/xpm_fifo）**32** 条，归属 vendor IP **11** 条。

## 2. Critical 明细

| # | 规则 | 归属 | 源 | 宿 |
|---:|---|---|---|---|
| 1 | CDC-1 | aurora | `rst_sync_reg[2]/C` | `u_aurora_a/support_reset_logic_i/reset_debounce_r_reg[0]/D` |
| 2 | CDC-1 | mig | `u_ddr4/inst/u_ddr4_mem_intfc/u_ddr_cal_top/calDone_gated_reg/C` | `u_fifo_a2ddr/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/FSM_onehot_gen_rst_ic.curr_wrst_state_reg[0]/D` |
| 3 | CDC-1 | mig | `u_ddr4/inst/u_ddr4_mem_intfc/u_ddr_cal_top/calDone_gated_reg/C` | `u_fifo_a2ddr/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/FSM_onehot_gen_rst_ic.curr_wrst_state_reg[1]/D` |
| 4 | CDC-1 | mig | `u_ddr4/inst/u_ddr4_mem_intfc/u_ddr_cal_top/calDone_gated_reg/C` | `u_fifo_a2ddr/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/FSM_onehot_gen_rst_ic.curr_wrst_state_reg[2]/D` |
| 5 | CDC-1 | mig | `u_ddr4/inst/u_ddr4_mem_intfc/u_ddr_cal_top/calDone_gated_reg/C` | `u_fifo_a2ddr/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/FSM_onehot_gen_rst_ic.curr_wrst_state_reg[3]/D` |
| 6 | CDC-1 | mig | `u_ddr4/inst/u_ddr4_mem_intfc/u_ddr_cal_top/calDone_gated_reg/C` | `u_fifo_a2ddr/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/FSM_onehot_gen_rst_ic.curr_wrst_state_reg[4]/D` |
| 7 | CDC-1 | mig | `u_ddr4/inst/u_ddr4_mem_intfc/u_ddr_cal_top/calDone_gated_reg/C` | `u_fifo_a2ddr/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/gen_rst_ic.fifo_wr_rst_ic_reg/D` |
| 8 | CDC-1 | mig | `u_ddr4/inst/u_ddr4_mem_intfc/u_ddr_cal_top/calDone_gated_reg/C` | `u_fifo_a2ddr/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/gen_rst_ic.rst_seq_reentered_reg/D` |
| 9 | CDC-1 | mig | `u_ddr4/inst/u_ddr4_mem_intfc/u_ddr_cal_top/calDone_gated_reg/C` | `u_fifo_a2ddr/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/gen_rst_ic.wr_rst_busy_ic_reg/D` |
| 10 | CDC-1 | xpm_fifo | `rst_a_sync_reg[1]/C` | `u_fifo_ack/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/FSM_onehot_gen_rst_ic.curr_wrst_state_reg[0]/D` |
| 11 | CDC-1 | xpm_fifo | `rst_a_sync_reg[1]/C` | `u_fifo_ack/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/FSM_onehot_gen_rst_ic.curr_wrst_state_reg[1]/D` |
| 12 | CDC-1 | xpm_fifo | `rst_a_sync_reg[1]/C` | `u_fifo_ack/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/FSM_onehot_gen_rst_ic.curr_wrst_state_reg[2]/D` |
| 13 | CDC-1 | xpm_fifo | `rst_a_sync_reg[1]/C` | `u_fifo_ack/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/FSM_onehot_gen_rst_ic.curr_wrst_state_reg[3]/D` |
| 14 | CDC-1 | xpm_fifo | `rst_a_sync_reg[1]/C` | `u_fifo_ack/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/FSM_onehot_gen_rst_ic.curr_wrst_state_reg[4]/D` |
| 15 | CDC-1 | xpm_fifo | `rst_a_sync_reg[1]/C` | `u_fifo_ack/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/gen_rst_ic.fifo_wr_rst_ic_reg/D` |
| 16 | CDC-1 | xpm_fifo | `rst_a_sync_reg[1]/C` | `u_fifo_ack/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/gen_rst_ic.rst_seq_reentered_reg/D` |
| 17 | CDC-1 | xpm_fifo | `rst_a_sync_reg[1]/C` | `u_fifo_ack/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/gen_rst_ic.wr_rst_busy_ic_reg/D` |
| 18 | CDC-1 | aurora | `rst_sync_reg[2]/C` | `u_aurora_b/support_reset_logic_i/reset_debounce_r_reg[0]/D` |
| 19 | CDC-1 | xpm_fifo | `rst_mac_sync_reg[1]_replica/C` | `u_fifo_outlet/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/FSM_onehot_gen_rst_ic.curr_wrst_state_reg[0]/D` |
| 20 | CDC-1 | xpm_fifo | `rst_mac_sync_reg[1]_replica/C` | `u_fifo_outlet/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/FSM_onehot_gen_rst_ic.curr_wrst_state_reg[1]/D` |
| 21 | CDC-1 | xpm_fifo | `rst_mac_sync_reg[1]_replica/C` | `u_fifo_outlet/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/FSM_onehot_gen_rst_ic.curr_wrst_state_reg[2]/D` |
| 22 | CDC-1 | xpm_fifo | `rst_mac_sync_reg[1]_replica/C` | `u_fifo_outlet/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/FSM_onehot_gen_rst_ic.curr_wrst_state_reg[3]/D` |
| 23 | CDC-1 | xpm_fifo | `rst_mac_sync_reg[1]_replica/C` | `u_fifo_outlet/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/FSM_onehot_gen_rst_ic.curr_wrst_state_reg[4]/D` |
| 24 | CDC-1 | xpm_fifo | `rst_mac_sync_reg[1]_replica/C` | `u_fifo_outlet/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/gen_rst_ic.fifo_wr_rst_ic_reg/D` |
| 25 | CDC-1 | xpm_fifo | `rst_mac_sync_reg[1]_replica/C` | `u_fifo_outlet/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/gen_rst_ic.rst_seq_reentered_reg/D` |
| 26 | CDC-1 | xpm_fifo | `rst_mac_sync_reg[1]_replica/C` | `u_fifo_outlet/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/gen_rst_ic.wr_rst_busy_ic_reg/D` |
| 27 | CDC-1 | aurora | `rst_sync_reg[2]/C` | `u_aurora_c/support_reset_logic_i/reset_debounce_r_reg[0]/D` |
| 28 | CDC-1 | xpm_fifo | `rst_c_sync_reg[1]/C` | `u_fifo_rev/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/FSM_onehot_gen_rst_ic.curr_wrst_state_reg[0]/D` |
| 29 | CDC-1 | xpm_fifo | `rst_c_sync_reg[1]/C` | `u_fifo_rev/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/FSM_onehot_gen_rst_ic.curr_wrst_state_reg[1]/D` |
| 30 | CDC-1 | xpm_fifo | `rst_c_sync_reg[1]/C` | `u_fifo_rev/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/FSM_onehot_gen_rst_ic.curr_wrst_state_reg[2]/D` |
| 31 | CDC-1 | xpm_fifo | `rst_c_sync_reg[1]/C` | `u_fifo_rev/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/FSM_onehot_gen_rst_ic.curr_wrst_state_reg[3]/D` |
| 32 | CDC-1 | xpm_fifo | `rst_c_sync_reg[1]/C` | `u_fifo_rev/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/FSM_onehot_gen_rst_ic.curr_wrst_state_reg[4]/D` |
| 33 | CDC-1 | xpm_fifo | `rst_c_sync_reg[1]/C` | `u_fifo_rev/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/gen_rst_ic.fifo_wr_rst_ic_reg/D` |
| 34 | CDC-1 | xpm_fifo | `rst_c_sync_reg[1]/C` | `u_fifo_rev/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/gen_rst_ic.rst_seq_reentered_reg/D` |
| 35 | CDC-1 | xpm_fifo | `rst_c_sync_reg[1]/C` | `u_fifo_rev/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/gen_rst_ic.wr_rst_busy_ic_reg/D` |
| 36 | CDC-1 | xpm_fifo | `rst_b_sync_reg[1]/C` | `u_fifo_out/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/FSM_onehot_gen_rst_ic.curr_wrst_state_reg[0]/D` |
| 37 | CDC-1 | xpm_fifo | `rst_b_sync_reg[1]/C` | `u_fifo_out/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/FSM_onehot_gen_rst_ic.curr_wrst_state_reg[1]/D` |
| 38 | CDC-1 | xpm_fifo | `rst_b_sync_reg[1]/C` | `u_fifo_out/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/FSM_onehot_gen_rst_ic.curr_wrst_state_reg[2]/D` |
| 39 | CDC-1 | xpm_fifo | `rst_b_sync_reg[1]/C` | `u_fifo_out/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/FSM_onehot_gen_rst_ic.curr_wrst_state_reg[3]/D` |
| 40 | CDC-1 | xpm_fifo | `rst_b_sync_reg[1]/C` | `u_fifo_out/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/FSM_onehot_gen_rst_ic.curr_wrst_state_reg[4]/D` |
| 41 | CDC-1 | xpm_fifo | `rst_b_sync_reg[1]/C` | `u_fifo_out/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/gen_rst_ic.fifo_wr_rst_ic_reg/D` |
| 42 | CDC-1 | xpm_fifo | `rst_b_sync_reg[1]/C` | `u_fifo_out/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/gen_rst_ic.rst_seq_reentered_reg/D` |
| 43 | CDC-1 | xpm_fifo | `rst_b_sync_reg[1]/C` | `u_fifo_out/gnuram_async_fifo.xpm_fifo_base_inst/xpm_fifo_rst_inst/gen_rst_ic.wr_rst_busy_ic_reg/D` |

## 3. 归属说明

- **aurora**：vendor IP（Aurora 64b66b）内部复位/时钟桥，XCI 原样使用，不在本设计修改范围；结构为厂商 XPM/专用逻辑
- **mig**：vendor IP（MIG DDR4 PHY/控制器）内部，XCI 原样使用；结构为厂商校准/PHY 逻辑
- **microblaze**：vendor IP（MicroBlaze/LMB/调试/中断）内部，BD 原样生成；结构为厂商复位同步器
- **vio**：vendor 调试核（VIO）内部
- **xpm_fifo**：本设计实例化的 XPM 异步 FIFO：格雷指针 + 4 级同步，属 CDC 合法形式之一
- **xpm_cdc**：本设计的 XPM_CDC 宏（single/array_single/handshake）：带 ASYNC_REG 与 scoped 约束
- **snapshot**：本设计的 xpm_cdc_handshake 快照桥：4 相握手，数据稳定后传
- **self_rtl**：自研 RTL：需逐条看结构（应为 2FF/XPM 同步器）
- **unknown**：未能归类，需人工复核
