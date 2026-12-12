# =============================================================================
# relay17_board.xdc - prj17 (PC2 physical board A / logical relay B / G2)
# -----------------------------------------------------------------------------
# Pin provenance (every group carries its source; do not edit from memory):
#   GE1 RGMII / sys_rst_n / LED / init_clk / GT refclk / SFP A-B control:
#     prj15 xdc/relay3_board.xdc L35-L78 (board built + A-S0 evidence)
#   SFP C control (J25/M26/M25):
#     aurora_64b66b_0_exdes.xdc:95,99,103 (vendor example)
#   UART (AE33/AF34, LVCMOS18):
#     KU_IO.xdc:27-28 and aurora_64b66b_0_exdes.xdc:155-156 (two independent sources)
#   DDR4 (107 pins): prj/project_10/prj_loop/xdc/aurora_mem_bridge.xdc L104-L210
#     (board-proven prj10 W0-W6; IOSTANDARD/IO timing supplied by the MIG IP)
#   GT lane map SFPA=X1Y11 / SFPB=X1Y9 / SFPC=X1Y10 is set by the three XCIs
#     (C_START_LANE), NOT in this file.
#
# XDC is a restricted Tcl subset: no if/foreach/puts (PITFALLS #2/#19).
# =============================================================================

## ---- bitstream config (official 39/53) ----
set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]
set_property CONFIG_MODE SPIx4 [current_design]
set_property BITSTREAM.CONFIG.CONFIGRATE 50 [current_design]
set_property BITSTREAM.CONFIG.SPI_BUSWIDTH 4 [current_design]
set_property BITSTREAM.CONFIG.UNUSEDPIN PULLNONE [current_design]
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]

## ---- clocks ----
create_clock -period 8.000  -name eth_rxc   [get_ports eth_rxc]
create_clock -period 6.400  -name gt_refclk [get_ports gt_refclk_p]
create_clock -period 10.000 -name init_clk  [get_ports init_clk_p]

## ---- GT refclk MGTREFCLK1_226 (T6/T5) 156.25 MHz ----
set_property PACKAGE_PIN T6 [get_ports gt_refclk_p]
set_property PACKAGE_PIN T5 [get_ports gt_refclk_n]

## ---- init clock: onboard 100 MHz diff (AK17/AK16) ----
set_property -dict {PACKAGE_PIN AK17 IOSTANDARD DIFF_HSTL_I_12} [get_ports init_clk_p]
set_property -dict {PACKAGE_PIN AK16 IOSTANDARD DIFF_HSTL_I_12} [get_ports init_clk_n]

## ---- system ----
set_property -dict {PACKAGE_PIN AC34 IOSTANDARD LVCMOS18} [get_ports sys_rst_n]

## ---- UART (CH340/FT2232H-B channel; S0C1 control at 115200 8N1) ----
set_property -dict {PACKAGE_PIN AE33 IOSTANDARD LVCMOS18} [get_ports uart_rxd]
set_property -dict {PACKAGE_PIN AF34 IOSTANDARD LVCMOS18} [get_ports uart_txd]
# AE33 落在 DDR4 校准字节组的 BITSLICE_1：校准期间该脚物理不可用。按 prj13 实测
# （[DRC PDRC-203]）显式承认此条件，否则 bitgen 拒绝运行。固件必须容忍上电早期
# 串口丢字节（PL 侧无法在 BISC 期间接收）。
set_property UNAVAILABLE_DURING_CALIBRATION TRUE [get_ports uart_rxd]

## ---- RGMII GE1 (YT8531 PHY, all LVCMOS18) ----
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

## ---- SFP A control (lane X1Y11) ----
set_property -dict {PACKAGE_PIN AF12 IOSTANDARD LVCMOS33} [get_ports sfpa_tx_disable]
set_property -dict {PACKAGE_PIN AF13 IOSTANDARD LVCMOS33} [get_ports sfpa_rs0]
set_property -dict {PACKAGE_PIN AE13 IOSTANDARD LVCMOS33} [get_ports sfpa_rs1]

## ---- SFP B control (lane X1Y9) ----
set_property -dict {PACKAGE_PIN AH12 IOSTANDARD LVCMOS33} [get_ports sfpb_tx_disable]
set_property -dict {PACKAGE_PIN AH11 IOSTANDARD LVCMOS33} [get_ports sfpb_rs0]
set_property -dict {PACKAGE_PIN AG11 IOSTANDARD LVCMOS33} [get_ports sfpb_rs1]

## ---- SFP C control (lane X1Y10) ----
set_property -dict {PACKAGE_PIN J25 IOSTANDARD LVCMOS33} [get_ports sfpc_tx_disable]
set_property -dict {PACKAGE_PIN M26 IOSTANDARD LVCMOS33} [get_ports sfpc_rs0]
set_property -dict {PACKAGE_PIN M25 IOSTANDARD LVCMOS33} [get_ports sfpc_rs1]

## ---- observation LEDs (T22/T23) ----
set_property -dict {PACKAGE_PIN T22 IOSTANDARD LVCMOS18} [get_ports led_loop]
set_property -dict {PACKAGE_PIN T23 IOSTANDARD LVCMOS18} [get_ports led_link]

## ---- DDR4 pins (107) - see header provenance ----
# dm_dbi_n 的 IOSTANDARD 在 MIG 的 par/ddr4_0.xdc 里按带引号的位名给出，顶层端口
# 未被覆盖时会触发 NSTD-1 Critical Warning（阻止出流）。此处按 MIG 同值显式补齐
# （POD12_DCI，DDR4 1.2V 数据掩码/DBI 脚）。
set_property IOSTANDARD POD12_DCI [get_ports {c0_ddr4_dm_dbi_n[*]}]
set_property PACKAGE_PIN AG14 [get_ports {c0_ddr4_adr[0]}]
set_property PACKAGE_PIN AF17 [get_ports {c0_ddr4_adr[1]}]
set_property PACKAGE_PIN AF15 [get_ports {c0_ddr4_adr[2]}]
set_property PACKAGE_PIN AJ14 [get_ports {c0_ddr4_adr[3]}]
set_property PACKAGE_PIN AD18 [get_ports {c0_ddr4_adr[4]}]
set_property PACKAGE_PIN AG17 [get_ports {c0_ddr4_adr[5]}]
set_property PACKAGE_PIN AE17 [get_ports {c0_ddr4_adr[6]}]
set_property PACKAGE_PIN AK18 [get_ports {c0_ddr4_adr[7]}]
set_property PACKAGE_PIN AD16 [get_ports {c0_ddr4_adr[8]}]
set_property PACKAGE_PIN AH18 [get_ports {c0_ddr4_adr[9]}]
set_property PACKAGE_PIN AD19 [get_ports {c0_ddr4_adr[10]}]
set_property PACKAGE_PIN AD15 [get_ports {c0_ddr4_adr[11]}]
set_property PACKAGE_PIN AL17 [get_ports {c0_ddr4_adr[13]}]
set_property PACKAGE_PIN AH16 [get_ports {c0_ddr4_adr[12]}]
set_property PACKAGE_PIN AL15 [get_ports {c0_ddr4_adr[14]}]
set_property PACKAGE_PIN AL19 [get_ports {c0_ddr4_adr[15]}]
set_property PACKAGE_PIN AM19 [get_ports {c0_ddr4_adr[16]}]
set_property PACKAGE_PIN AG15 [get_ports {c0_ddr4_ba[0]}]
set_property PACKAGE_PIN AL18 [get_ports {c0_ddr4_ba[1]}]
set_property PACKAGE_PIN AJ15 [get_ports {c0_ddr4_bg[0]}]
set_property PACKAGE_PIN AE16 [get_ports {c0_ddr4_ck_t[0]}]
set_property PACKAGE_PIN AE15 [get_ports {c0_ddr4_ck_c[0]}]
set_property PACKAGE_PIN AE18 [get_ports {c0_ddr4_cs_n[0]}]
set_property PACKAGE_PIN AJ16 [get_ports {c0_ddr4_cke[0]}]
set_property PACKAGE_PIN AG19 [get_ports {c0_ddr4_odt[0]}]
set_property PACKAGE_PIN AF18 [get_ports c0_ddr4_act_n]
set_property PACKAGE_PIN AG16 [get_ports c0_ddr4_reset_n]
set_property PACKAGE_PIN AL34 [get_ports {c0_ddr4_dq[63]}]
set_property PACKAGE_PIN AN33 [get_ports {c0_ddr4_dq[62]}]
set_property PACKAGE_PIN AM34 [get_ports {c0_ddr4_dq[61]}]
set_property PACKAGE_PIN AN32 [get_ports {c0_ddr4_dq[60]}]
set_property PACKAGE_PIN AM32 [get_ports {c0_ddr4_dq[59]}]
set_property PACKAGE_PIN AP31 [get_ports {c0_ddr4_dq[58]}]
set_property PACKAGE_PIN AP33 [get_ports {c0_ddr4_dq[57]}]
set_property PACKAGE_PIN AN31 [get_ports {c0_ddr4_dq[56]}]
set_property PACKAGE_PIN AK31 [get_ports {c0_ddr4_dq[55]}]
set_property PACKAGE_PIN AJ30 [get_ports {c0_ddr4_dq[54]}]
set_property PACKAGE_PIN AJ34 [get_ports {c0_ddr4_dq[53]}]
set_property PACKAGE_PIN AH32 [get_ports {c0_ddr4_dq[52]}]
set_property PACKAGE_PIN AK32 [get_ports {c0_ddr4_dq[51]}]
set_property PACKAGE_PIN AJ31 [get_ports {c0_ddr4_dq[50]}]
set_property PACKAGE_PIN AH34 [get_ports {c0_ddr4_dq[49]}]
set_property PACKAGE_PIN AH31 [get_ports {c0_ddr4_dq[48]}]
set_property PACKAGE_PIN AN27 [get_ports {c0_ddr4_dq[47]}]
set_property PACKAGE_PIN AL30 [get_ports {c0_ddr4_dq[46]}]
set_property PACKAGE_PIN AN28 [get_ports {c0_ddr4_dq[45]}]
set_property PACKAGE_PIN AL29 [get_ports {c0_ddr4_dq[44]}]
set_property PACKAGE_PIN AP28 [get_ports {c0_ddr4_dq[43]}]
set_property PACKAGE_PIN AM29 [get_ports {c0_ddr4_dq[42]}]
set_property PACKAGE_PIN AP29 [get_ports {c0_ddr4_dq[41]}]
set_property PACKAGE_PIN AM30 [get_ports {c0_ddr4_dq[40]}]
set_property PACKAGE_PIN AH27 [get_ports {c0_ddr4_dq[39]}]
set_property PACKAGE_PIN AK28 [get_ports {c0_ddr4_dq[38]}]
set_property PACKAGE_PIN AH28 [get_ports {c0_ddr4_dq[37]}]
set_property PACKAGE_PIN AK27 [get_ports {c0_ddr4_dq[36]}]
set_property PACKAGE_PIN AJ28 [get_ports {c0_ddr4_dq[35]}]
set_property PACKAGE_PIN AM27 [get_ports {c0_ddr4_dq[34]}]
set_property PACKAGE_PIN AK26 [get_ports {c0_ddr4_dq[33]}]
set_property PACKAGE_PIN AM26 [get_ports {c0_ddr4_dq[32]}]
set_property PACKAGE_PIN AM24 [get_ports {c0_ddr4_dq[31]}]
set_property PACKAGE_PIN AP23 [get_ports {c0_ddr4_dq[30]}]
set_property PACKAGE_PIN AP25 [get_ports {c0_ddr4_dq[29]}]
set_property PACKAGE_PIN AN23 [get_ports {c0_ddr4_dq[28]}]
set_property PACKAGE_PIN AN24 [get_ports {c0_ddr4_dq[27]}]
set_property PACKAGE_PIN AN22 [get_ports {c0_ddr4_dq[26]}]
set_property PACKAGE_PIN AP24 [get_ports {c0_ddr4_dq[25]}]
set_property PACKAGE_PIN AM22 [get_ports {c0_ddr4_dq[24]}]
set_property PACKAGE_PIN AL25 [get_ports {c0_ddr4_dq[23]}]
set_property PACKAGE_PIN AK23 [get_ports {c0_ddr4_dq[22]}]
set_property PACKAGE_PIN AL24 [get_ports {c0_ddr4_dq[21]}]
set_property PACKAGE_PIN AL20 [get_ports {c0_ddr4_dq[20]}]
set_property PACKAGE_PIN AL23 [get_ports {c0_ddr4_dq[19]}]
set_property PACKAGE_PIN AL22 [get_ports {c0_ddr4_dq[18]}]
set_property PACKAGE_PIN AM20 [get_ports {c0_ddr4_dq[17]}]
set_property PACKAGE_PIN AK22 [get_ports {c0_ddr4_dq[16]}]
set_property PACKAGE_PIN AH22 [get_ports {c0_ddr4_dq[15]}]
set_property PACKAGE_PIN AG24 [get_ports {c0_ddr4_dq[14]}]
set_property PACKAGE_PIN AJ24 [get_ports {c0_ddr4_dq[13]}]
set_property PACKAGE_PIN AG25 [get_ports {c0_ddr4_dq[12]}]
set_property PACKAGE_PIN AH23 [get_ports {c0_ddr4_dq[11]}]
set_property PACKAGE_PIN AF23 [get_ports {c0_ddr4_dq[10]}]
set_property PACKAGE_PIN AJ23 [get_ports {c0_ddr4_dq[9]}]
set_property PACKAGE_PIN AF24 [get_ports {c0_ddr4_dq[8]}]
set_property PACKAGE_PIN AE23 [get_ports {c0_ddr4_dq[7]}]
set_property PACKAGE_PIN AE22 [get_ports {c0_ddr4_dq[6]}]
set_property PACKAGE_PIN AG22 [get_ports {c0_ddr4_dq[5]}]
set_property PACKAGE_PIN AD20 [get_ports {c0_ddr4_dq[4]}]
set_property PACKAGE_PIN AG20 [get_ports {c0_ddr4_dq[3]}]
set_property PACKAGE_PIN AF20 [get_ports {c0_ddr4_dq[2]}]
set_property PACKAGE_PIN AF22 [get_ports {c0_ddr4_dq[1]}]
set_property PACKAGE_PIN AE20 [get_ports {c0_ddr4_dq[0]}]
set_property PACKAGE_PIN AG21 [get_ports {c0_ddr4_dqs_t[0]}]
set_property PACKAGE_PIN AH24 [get_ports {c0_ddr4_dqs_t[1]}]
set_property PACKAGE_PIN AJ20 [get_ports {c0_ddr4_dqs_t[2]}]
set_property PACKAGE_PIN AP20 [get_ports {c0_ddr4_dqs_t[3]}]
set_property PACKAGE_PIN AL27 [get_ports {c0_ddr4_dqs_t[4]}]
set_property PACKAGE_PIN AN29 [get_ports {c0_ddr4_dqs_t[5]}]
set_property PACKAGE_PIN AH33 [get_ports {c0_ddr4_dqs_t[6]}]
set_property PACKAGE_PIN AN34 [get_ports {c0_ddr4_dqs_t[7]}]
set_property PACKAGE_PIN AL32 [get_ports {c0_ddr4_dm_dbi_n[7]}]
set_property PACKAGE_PIN AJ29 [get_ports {c0_ddr4_dm_dbi_n[6]}]
set_property PACKAGE_PIN AN26 [get_ports {c0_ddr4_dm_dbi_n[5]}]
set_property PACKAGE_PIN AH26 [get_ports {c0_ddr4_dm_dbi_n[4]}]
set_property PACKAGE_PIN AM21 [get_ports {c0_ddr4_dm_dbi_n[3]}]
set_property PACKAGE_PIN AJ21 [get_ports {c0_ddr4_dm_dbi_n[2]}]
set_property PACKAGE_PIN AE25 [get_ports {c0_ddr4_dm_dbi_n[1]}]
set_property PACKAGE_PIN AD21 [get_ports {c0_ddr4_dm_dbi_n[0]}]

# GE1 source-synchronous DDR timing: conditional budgets from the same-port
# prj14 r2 board analysis, not a PHY measurement on this relay. A-S0/R6 must
# validate the actual board and PHY setup.
set_property USER_CLOCK_ROOT X2Y4 [get_nets -of_objects [get_pins -hier -filter {NAME =~ *u_rgmii_rx/BUFG_inst/O}]]
set_input_delay -clock [get_clocks eth_rxc] -min 2.800 [get_ports {eth_rxd[*] eth_rx_ctl}]
set_input_delay -clock [get_clocks eth_rxc] -max 3.400 [get_ports {eth_rxd[*] eth_rx_ctl}]
set_input_delay -clock [get_clocks eth_rxc] -clock_fall -min 2.800 -add_delay [get_ports {eth_rxd[*] eth_rx_ctl}]
set_input_delay -clock [get_clocks eth_rxc] -clock_fall -max 3.400 -add_delay [get_ports {eth_rxd[*] eth_rx_ctl}]

create_generated_clock -name eth_txc_fwd \
    -source [get_pins -hier -filter {NAME =~ *u_oddr_txc/CLKDIV}] \
    -divide_by 1 [get_ports eth_txc]
set_output_delay -clock [get_clocks eth_txc_fwd] -min 0.750 [get_ports {eth_txd[*] eth_tx_ctl}]
set_output_delay -clock [get_clocks eth_txc_fwd] -max 3.100 [get_ports {eth_txd[*] eth_tx_ctl}]
set_output_delay -clock [get_clocks eth_txc_fwd] -clock_fall -min 0.750 -add_delay [get_ports {eth_txd[*] eth_tx_ctl}]
set_output_delay -clock [get_clocks eth_txc_fwd] -clock_fall -max 3.100 -add_delay [get_ports {eth_txd[*] eth_tx_ctl}]

# Three asynchronous clock groups. All application-domain crossings are
# carried by XPM CDC primitives whose scoped constraints are generated by the
# IP; ui_clk is a generated clock of init_clk through the MIG MMCM, so it is
# covered by the init_clk group.
set_clock_groups -asynchronous \
    -group [get_clocks -include_generated_clocks init_clk] \
    -group [get_clocks -include_generated_clocks eth_rxc] \
    -group [get_clocks -include_generated_clocks gt_refclk]

# Slow asynchronous single-bit controls.
set_false_path -from [get_ports uart_rxd]
set_false_path -to [get_ports {led_link led_loop uart_txd}]

# Aurora IP internal CDC and bufg_gt_clr exceptions (identical to the official
# example design's XDC).
set_false_path -quiet -to [get_pins -quiet -hier *aurora_64b66b_*_cdc_to*/D]
set_false_path -quiet -through [get_pins -quiet -hier *bufg_gt_clr_delayed_reg*/Q]
