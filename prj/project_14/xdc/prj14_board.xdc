# =============================================================================
# prj14_board.xdc — prj14 首版（纯硬件整帧转发）板级约束
# -----------------------------------------------------------------------------
# 来源与归属
#   · 引脚表：逐条沿用 D:/FPGA/prj/project_13/xdc/aurora_mem_bridge.xdc（已上板签收）
#     GE1 RGMII 12 根 + PHY 复位 + SFPA 控制 3 根 + MGTREFCLK1_226 + init_clk 100M
#   · 时钟组与 Aurora 内部例外：沿用同文件 §"时钟域/例外约束"（prj13 实测 WNS=-2.661
#     的根因记录在同一处注释里；本文件按三源时钟改成三组写法）
#   · 刻意不含：DDR4 107 行引脚（首版无 MIG）、UART（首版无软核，管理走 JTAG/VIO）
#   · 特别注意：XDC 里不能用 if / puts / foreach —— Vivado 只支持受限 Tcl 子集，
#     实测会报 CRITICAL WARNING [Designutils 20-1307] 且整段约束被丢弃
#     （prj13 同一文件第 85-86 行的实测记录）
# -----------------------------------------------------------------------------
# ⚠ RGMII 定时区（本文件 §5）的延迟数值是 PROVISIONAL：
#   本机没有 YT8531 数据手册里的 Tco 与板上走线长度实测，§5 的 min/max 是按
#   「RGMII 2.0 的 ±500 ps 建立/保持口径 + PHY 内部延迟档位」推的预算，不是标定值。
#   计划 §3.3 明确要求「实测前避免把已有 1250 ps 当两板最优值」，故：
#     - RTL 侧把 RX/TX 延迟做成参数（默认取本文件 §5 的中心值）
#     - 放行前用实现后的 IO 报告 + 上板延迟扫描标定，标定结果回写本文件并把
#       本段标记改成 CALIBRATED（含日期与证据路径）
# =============================================================================

## ---- bitstream config（官方 39/53，沿用 prj13）----
set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]
set_property CONFIG_MODE SPIx4 [current_design]
set_property BITSTREAM.CONFIG.CONFIGRATE 50 [current_design]
set_property BITSTREAM.CONFIG.SPI_BUSWIDTH 4 [current_design]
set_property BITSTREAM.CONFIG.UNUSEDPIN PULLNONE [current_design]
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]

# =============================================================================
# §1 时钟
# =============================================================================
# RGMII 接收时钟 125 MHz（PHY 提供，8.000 ns）
create_clock -period 8.000 -name eth_rxc [get_ports eth_rxc]
# GT 参考时钟 156.25 MHz（MGTREFCLK1_226 = T6/T5，IBERT 实测定版）
create_clock -period 6.400 -name gt_refclk [get_ports gt_refclk_p]
# Aurora init clock 100 MHz 差分（AK17/AK16，独立于恢复时钟）
# 本设计同时把它当作常跑的板级管理时钟（VIO、计数器、角色配置都挂这个域）
create_clock -period 10.000 -name init_clk [get_ports init_clk_p]

# =============================================================================
# §2 时钟组（三源互不相关）
# -----------------------------------------------------------------------------
# 三个时钟没有共同祖先：eth_rxc 来自 PHY 晶振，gt_refclk 来自 MGTREFCLK1_226，
# init_clk 来自板载 100M 差分。跨域全部走 XPM 异步 FIFO / 2FF 同步器，
# 故声明为互不相关，否则 Vivado 会对无共同祖先的时钟对做建立/保持分析并报假违例。
# prj13 实测：不加时钟组时首轮 WNS = -2.661 ns，失败路径全在 Aurora 内部 CDC
# 与跨域指针（见 project_13/xdc/aurora_mem_bridge.xdc:68-93 的原始记录）。
# =============================================================================
set_clock_groups -asynchronous \
    -group [get_clocks init_clk   -include_generated_clocks] \
    -group [get_clocks gt_refclk  -include_generated_clocks] \
    -group [get_clocks eth_rxc    -include_generated_clocks]

# Aurora IP 内部 CDC 与 bufg_gt_clr 的例外（与官方 exdes 逐字一致）
set_false_path -quiet -to [get_pins -quiet -hier *aurora_64b66b_*_cdc_to*/D]
set_false_path -quiet -through [get_pins -quiet -hier *bufg_gt_clr_delayed_reg*/Q]

# =============================================================================
# §3 引脚 —— GE1 RGMII（YT8531 PHY，全部 LVCMOS18）
# =============================================================================
set_property -dict {PACKAGE_PIN AC31 IOSTANDARD LVCMOS18} [get_ports eth_rxc]
set_property -dict {PACKAGE_PIN Y33  IOSTANDARD LVCMOS18} [get_ports eth_rx_ctl]
set_property -dict {PACKAGE_PIN W33  IOSTANDARD LVCMOS18} [get_ports {eth_rxd[0]}]
set_property -dict {PACKAGE_PIN W34  IOSTANDARD LVCMOS18} [get_ports {eth_rxd[1]}]
set_property -dict {PACKAGE_PIN V33  IOSTANDARD LVCMOS18} [get_ports {eth_rxd[2]}]
set_property -dict {PACKAGE_PIN AC32 IOSTANDARD LVCMOS18} [get_ports {eth_rxd[3]}]
set_property -dict {PACKAGE_PIN Y32  IOSTANDARD LVCMOS18} [get_ports eth_txc]
set_property -dict {PACKAGE_PIN AE32 IOSTANDARD LVCMOS18} [get_ports eth_tx_ctl]
set_property -dict {PACKAGE_PIN Y31  IOSTANDARD LVCMOS18} [get_ports {eth_txd[0]}]
set_property -dict {PACKAGE_PIN AF32 IOSTANDARD LVCMOS18} [get_ports {eth_txd[1]}]
set_property -dict {PACKAGE_PIN AF30 IOSTANDARD LVCMOS18} [get_ports {eth_txd[2]}]
set_property -dict {PACKAGE_PIN AG30 IOSTANDARD LVCMOS18} [get_ports {eth_txd[3]}]
set_property -dict {PACKAGE_PIN AA33 IOSTANDARD LVCMOS18} [get_ports eth_rst_n]

# =============================================================================
# §4 引脚 —— GT 参考时钟 / init clock / SFP 控制 / 系统 / LED
# =============================================================================
## ---- GT refclk: MGTREFCLK1_226 (T6/T5) 156.25 MHz ----
set_property PACKAGE_PIN T6 [get_ports gt_refclk_p]
set_property PACKAGE_PIN T5 [get_ports gt_refclk_n]

## ---- init clock: onboard 100 MHz diff (AK17/AK16) ----
set_property -dict {PACKAGE_PIN AK17 IOSTANDARD DIFF_HSTL_I_12} [get_ports init_clk_p]
set_property -dict {PACKAGE_PIN AK16 IOSTANDARD DIFF_HSTL_I_12} [get_ports init_clk_n]

## ---- SFP 控制脚（SFPA = X1Y11，本设计的 Aurora lane；LVCMOS33）----
set_property -dict {PACKAGE_PIN AF12 IOSTANDARD LVCMOS33} [get_ports sfp_tx_disable]
set_property -dict {PACKAGE_PIN AF13 IOSTANDARD LVCMOS33} [get_ports sfp_rs0]
set_property -dict {PACKAGE_PIN AE13 IOSTANDARD LVCMOS33} [get_ports sfp_rs1]

## ---- 系统 ----
set_property -dict {PACKAGE_PIN AC34 IOSTANDARD LVCMOS18} [get_ports sys_rst_n]
set_property -dict {PACKAGE_PIN Y30  IOSTANDARD LVCMOS18} [get_ports key]

## ---- 观测 LED（T22/T23）----
set_property -dict {PACKAGE_PIN T22 IOSTANDARD LVCMOS18} [get_ports led_link]
set_property -dict {PACKAGE_PIN T23 IOSTANDARD LVCMOS18} [get_ports led_loop]

# =============================================================================
# RGMII diagnostic timing budget
# Conditional RX input aperture, referenced to the preceding DDR edge.
# The first routed D-fix-style clock tree gave hold -1.542 ns at min 1.000
# and setup +1.795 ns at max 1.900. With the 1250 ps initial tap setting,
# the all-lane zero-margin pin interval on that route was 2.542..3.695 ns.
# Recheck 2.800..3.400 ns with explicit margin on the new route. This
# aperture is a requirement on the external RX waveform for the candidate.
# Board delay, edge pairing and runtime tap settings still need P0 evidence.
# TX has a separate external delay envelope below.
set_input_delay -clock [get_clocks eth_rxc] -max 3.400 [get_ports {eth_rxd[*] eth_rx_ctl}]
set_input_delay -clock [get_clocks eth_rxc] -min 2.800 [get_ports {eth_rxd[*] eth_rx_ctl}]
set_input_delay -clock [get_clocks eth_rxc] -clock_fall -max 3.400 -add_delay [get_ports {eth_rxd[*] eth_rx_ctl}]
set_input_delay -clock [get_clocks eth_rxc] -clock_fall -min 2.800 -add_delay [get_ports {eth_rxd[*] eth_rx_ctl}]

# Both TXC and TX data use the unshifted RXC-derived GMII clock.
# Vivado 2023.1 maps the TXC ODDRE1 to OSERDESE3 CLKDIV.
create_generated_clock -name eth_txc_fwd \
    -source [get_pins -hier -filter {NAME =~ *u_oddr_txc/CLKDIV}] \
    -divide_by 1 [get_ports eth_txc]

# Conditional diagnostic envelope, not a claim about the installed PHY.
# Both clock edges use a PHY sample offset of 1.95..2.10 ns, at least 3.90 ns
# between TXC edges, and +/-0.05 ns data-to-clock board skew. Motorcomm
# datasheet Table 95 quotes 1.0 ns receiver setup/hold; the 1.95 ns setting
# is the nominal 13th YT8531 TX tap. Verify A003 and real edges in P0.
# With coincident FPGA clock/data launch, Vivado checks setup 4 ns later:
# max = 4.00 - 1.95 + 1.00 + 0.05 = 3.10 ns.
# Same-edge hold includes the 3.90 ns minimum interval to the next data edge:
# min = 3.90 - 2.10 - 1.00 - 0.05 = 0.75 ns.
set_output_delay -clock [get_clocks eth_txc_fwd] -max 3.100 [get_ports {eth_txd[*] eth_tx_ctl}]
set_output_delay -clock [get_clocks eth_txc_fwd] -min 0.750 [get_ports {eth_txd[*] eth_tx_ctl}]
set_output_delay -clock [get_clocks eth_txc_fwd] -clock_fall -max 3.100 -add_delay [get_ports {eth_txd[*] eth_tx_ctl}]
set_output_delay -clock [get_clocks eth_txc_fwd] -clock_fall -min 0.750 -add_delay [get_ports {eth_txd[*] eth_tx_ctl}]

# =============================================================================
# §5.5 非业务 I/O 的 false path（2026-12-04 补齐）
# -----------------------------------------------------------------------------
# 依据：r0 的 post-route 未约束检查给出
#   "There is 1 input port with no input delay specified. (HIGH)"
#   "There are 2 ports with no output delay specified. (HIGH)"
# 逐个对号：输入只有 key（未使用的按键，RTL 里完全不参与逻辑）；
# 输出是 led_link / led_loop（状态灯，clk_aur 域的 1 位寄存器直连引脚）。
# 业务数据通路 eth_rxd/eth_rx_ctl（input delay）与 eth_txd/eth_tx_ctl
# （挂 eth_txc_fwd 的 output delay）都已约束，不受影响。
# 这里把这三个非业务端点显式声明为 false path，让"业务 I/O 无未约束端点"
# 这条判据可以闭合成 0，而不是靠"看一眼觉得没关系"。
# =============================================================================
set_false_path -from [get_ports key]
set_false_path -to   [get_ports {led_link led_loop}]
# sys_rst_n 刻意**不**加 false path（2026-12-04 实测对比过两种写法）：
#   · 加了 set_false_path -from [get_ports sys_rst_n] 之后，check_timing 的
#     "no_input_delay" 确实从 1 变 0，但 report_cdc 会把这条复位路径判成
#     CDC-7 Critical "Asynchronous reset unknown CDC circuitry"（因为路径被用户
#     false path 罩住，报告就看不到复位同步器了）—— 等于自己制造一个 Critical。
#   · 不加的话，report_cdc 能正常识别各域复位同步器（CDC-9 Info），代价只是
#     check_timing 报 1 条 "1 input port with no input delay specified: sys_rst_n"。
# 后者是**异步复位输入**，本来就不存在需要对齐的建立/保持关系，也不是业务 I/O；
# 业务数据口 eth_rxd/eth_rx_ctl/eth_txd/eth_tx_ctl 的 input/output delay 都在 §5。
# 所以这里保留不加，并在交付文档里把它作为「已解释项」列出。
# =============================================================================
# §6 首版刻意不加的约束（写下来，避免被当成遗漏）
# -----------------------------------------------------------------------------
#   · 没有 set_false_path 到 VIO 的 hub —— VIO 走 JTAG 调试桥，不是时序路径
#   · 没有 set_max_delay / set_min_delay 跨 init_clk ↔ eth_rxc —— 跨域全部
#     走 XPM 异步 FIFO，已由 §2 的时钟组覆盖
#   · 没有 DDR4 引脚约束 —— 首版数据面旁路外部 DDR4（计划 §3 数据面图）
#   · 没有 UART 引脚约束 —— 首版无软核，角色配置走 VIO（计划 §4 阶段 2）
# =============================================================================
