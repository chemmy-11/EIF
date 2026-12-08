# =============================================================================
# relay3_board.xdc — prj15 v2.0 中继板 B（三光口 + GE1）引脚与时钟约束
# -----------------------------------------------------------------------------
# 引脚来源（每条都带出处，不许凭记忆改）：
#   · GE1 RGMII / sys_rst_n / key / LED / init_clk / GT refclk：
#     prj13 D-fix xdc/aurora_mem_bridge.xdc（cbfd3045，实板验证过）
#   · SFPA 控制脚 AF12/AF13/AE13、SFPB 控制脚 AH12/AH11/AG11：同上
#   · SFPC 控制脚 J25 / M26 / M25：官方 Aurora 例程
#     prj/aurora_64b66b_loop_ex/aurora_64b66b_0_ex/imports/aurora_64b66b_0_exdes.xdc:95,99,103
#     （sfp_tx_disable[2] / sfp_rs0[2] / sfp_rs1[2]，IOSTANDARD LVCMOS33）
#   · 光口 ↔ GT lane 映射：SFPA=X1Y11 / SFPB=X1Y9 / SFPC=X1Y10（同 quad X1Y2）
#     由三个 XCI 的 C_START_LANE 决定，不在 XDC 里写 LOC。
#
# 注意：XDC 是受限 Tcl 子集，不能用 if/foreach/puts（PITFALLS #2/#19）。
# =============================================================================

## ---- bitstream config（官方 39/53）----
set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]
set_property CONFIG_MODE SPIx4 [current_design]
set_property BITSTREAM.CONFIG.CONFIGRATE 50 [current_design]
set_property BITSTREAM.CONFIG.SPI_BUSWIDTH 4 [current_design]
set_property BITSTREAM.CONFIG.UNUSEDPIN PULLNONE [current_design]
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]

## ---- clocks ----
# GE1 RGMII 接收时钟 125M（PHY 提供）
create_clock -period 8.000  -name eth_rxc   [get_ports eth_rxc]
# GT 参考时钟 156.25M（MGTREFCLK1_226 = T6/T5，IBERT 实测定版）
create_clock -period 6.400  -name gt_refclk [get_ports gt_refclk_p]
# Aurora init clock 100M 差分（AK17/AK16）
create_clock -period 10.000 -name init_clk  [get_ports init_clk_p]

## ---- GT refclk: MGTREFCLK1_226 (T6/T5) 156.25MHz ----
set_property PACKAGE_PIN T6 [get_ports gt_refclk_p]
set_property PACKAGE_PIN T5 [get_ports gt_refclk_n]

## ---- init clock: onboard 100MHz diff (AK17/AK16) ----
set_property -dict {PACKAGE_PIN AK17 IOSTANDARD DIFF_HSTL_I_12} [get_ports init_clk_p]
set_property -dict {PACKAGE_PIN AK16 IOSTANDARD DIFF_HSTL_I_12} [get_ports init_clk_n]

## ---- 系统 ----
set_property -dict {PACKAGE_PIN AC34 IOSTANDARD LVCMOS18} [get_ports sys_rst_n]
set_property -dict {PACKAGE_PIN Y30  IOSTANDARD LVCMOS18} [get_ports key]

## ---- RGMII GE1 (YT8531 PHY, 全部 LVCMOS18) ----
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

## ---- SFPA 控制脚（光口 A = X1Y11）----
set_property -dict {PACKAGE_PIN AF12 IOSTANDARD LVCMOS33} [get_ports sfp_tx_disable]
set_property -dict {PACKAGE_PIN AF13 IOSTANDARD LVCMOS33} [get_ports sfp_rs0]
set_property -dict {PACKAGE_PIN AE13 IOSTANDARD LVCMOS33} [get_ports sfp_rs1]

## ---- SFPB 控制脚（光口 B = X1Y9）----
set_property -dict {PACKAGE_PIN AH12 IOSTANDARD LVCMOS33} [get_ports sfpb_tx_disable]
set_property -dict {PACKAGE_PIN AH11 IOSTANDARD LVCMOS33} [get_ports sfpb_rs0]
set_property -dict {PACKAGE_PIN AG11 IOSTANDARD LVCMOS33} [get_ports sfpb_rs1]

## ---- SFPC 控制脚（光口 C = X1Y10；来源见文件头）----
set_property -dict {PACKAGE_PIN J25 IOSTANDARD LVCMOS33} [get_ports sfpc_tx_disable]
set_property -dict {PACKAGE_PIN M26 IOSTANDARD LVCMOS33} [get_ports sfpc_rs0]
set_property -dict {PACKAGE_PIN M25 IOSTANDARD LVCMOS33} [get_ports sfpc_rs1]

## ---- 观测 LED（T22/T23）----
set_property -dict {PACKAGE_PIN T22 IOSTANDARD LVCMOS18} [get_ports led_loop]
set_property -dict {PACKAGE_PIN T23 IOSTANDARD LVCMOS18} [get_ports led_link]

# GE1 source-synchronous DDR timing. The numerical windows are conditional
# budgets from the same-port prj14 r2 board analysis, not a PHY measurement
# on this relay. A-S0 must validate the actual board and PHY setup.
# Center the GE1 global-clock tree at the GE1 input clock region (AC31).
# This reduces capture insertion delay while preserving the PHY budget.
set_property USER_CLOCK_ROOT X2Y4 [get_nets -of_objects [get_pins -hier -filter {NAME =~ *u_rgmii_rx/BUFG_inst/O}]]
set_input_delay -clock [get_clocks eth_rxc] -min 2.800 [get_ports {eth_rxd[*] eth_rx_ctl}]
set_input_delay -clock [get_clocks eth_rxc] -max 3.400 [get_ports {eth_rxd[*] eth_rx_ctl}]
set_input_delay -clock [get_clocks eth_rxc] -clock_fall -min 2.800 -add_delay [get_ports {eth_rxd[*] eth_rx_ctl}]
set_input_delay -clock [get_clocks eth_rxc] -clock_fall -max 3.400 -add_delay [get_ports {eth_rxd[*] eth_rx_ctl}]

# Vivado 2023.1 places the TXC ODDRE1 at an OSERDESE3 CLKDIV.
create_generated_clock -name eth_txc_fwd \
    -source [get_pins -hier -filter {NAME =~ *u_oddr_txc/CLKDIV}] \
    -divide_by 1 [get_ports eth_txc]
set_output_delay -clock [get_clocks eth_txc_fwd] -min 0.750 [get_ports {eth_txd[*] eth_tx_ctl}]
set_output_delay -clock [get_clocks eth_txc_fwd] -max 3.100 [get_ports {eth_txd[*] eth_tx_ctl}]
set_output_delay -clock [get_clocks eth_txc_fwd] -clock_fall -min 0.750 -add_delay [get_ports {eth_txd[*] eth_tx_ctl}]
set_output_delay -clock [get_clocks eth_txc_fwd] -clock_fall -max 3.100 -add_delay [get_ports {eth_txd[*] eth_tx_ctl}]

# Preserve the scoped XPM constraints on application-clock crossings.
# Only the init clock and the GT auxiliary clocks (no application user
# clocks) retain the unrelated-clock treatment from the IP setup.
set_clock_groups -asynchronous \
    -group [get_clocks -include_generated_clocks init_clk] \
    -group [get_clocks -include_generated_clocks eth_rxc]
set_clock_groups -asynchronous \
    -group [get_clocks -include_generated_clocks init_clk] \
    -group [get_clocks -include_generated_clocks gt_refclk]
set_clock_groups -asynchronous \
    -group [get_clocks -include_generated_clocks eth_rxc] \
    -group [filter [get_clocks -include_generated_clocks gt_refclk] {NAME != clk_a && NAME != clk_b && NAME != clk_c}]

# The only direct application-domain controls are single-bit link levels.
set_false_path -to [get_pins -hier -regexp {.*u_core/(a_up_b|b_up_a|c_up_mac)_reg\[0\]/D}]
set_false_path -from [get_ports key]
set_false_path -to [get_ports {led_link led_loop}]

# --- Aurora IP 内部 CDC 与 bufg_gt_clr 的例外（与官方 exdes 逐字一致）---
set_false_path -quiet -to [get_pins -quiet -hier *aurora_64b66b_*_cdc_to*/D]
set_false_path -quiet -through [get_pins -quiet -hier *bufg_gt_clr_delayed_reg*/Q]
