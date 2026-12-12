# =============================================================================
# create_bd_prj17.tcl -- prj17 的 MicroBlaze 控制面 BD（mb_ctrl）
# -----------------------------------------------------------------------------
# 基底：prj13 scripts/create_bd_b.tcl（同一配方，2023.1 实板验证过的 MicroBlaze
#   + LMB + MDM + axi_interconnect + UARTLite），本工程差异：
#   · NUM_MI=2（UARTLite + 本工程 AXI-Lite 寄存器），无 DMA；
#   · UARTLite 波特率 115200（S0C1 起点，S0-v2-rc1 §2）；
#   · AXI-Lite 从机换成本工程 rtl/relay17_ctrl_axil.v（module reference），
#     其非 AXI 引脚全部引到顶层；
#   · 时钟只有 clk_100m（BD 内无 clk_wiz；MIG/ui_clk 不进 BD）。
# 幂等：先删旧 BD 目录再建。
# =============================================================================
set script_dir [file normalize [file dirname [info script]]]
set prj_root   [file normalize [file join $script_dir ..]]

if {[llength [get_projects -quiet]] == 0} {
    error "BD: 没有打开的工程（先跑 create_project.tcl）"
}

# ---- 幂等清理 ----
if {[llength [get_bd_designs -quiet mb_ctrl]]} {
    close_bd_design [get_bd_designs mb_ctrl]
}
foreach f [get_files -quiet *.bd] {
    remove_files -quiet $f
}
file delete -force [file join $prj_root vivado prj17.srcs sources_1 bd mb_ctrl]

# 模块引用要求源文件已在工程里
if {[llength [get_files -quiet relay17_ctrl_axil.v]] == 0} {
    add_files -fileset sources_1 [file join $prj_root rtl relay17_ctrl_axil.v]
}

#---- --------------------------------------------------------------------
# 本地存储器层次单元（project_1 配方逐字复用）
#---- --------------------------------------------------------------------
proc create_hier_cell_microblaze_0_local_memory { parentCell nameHier } {
  if { $parentCell eq "" || $nameHier eq "" } { error "local_memory: empty arg" }
  set parentObj [get_bd_cells $parentCell]
  current_bd_instance $parentObj
  set hier_obj [create_bd_cell -type hier $nameHier]
  current_bd_instance $hier_obj

  create_bd_intf_pin -mode MirroredMaster -vlnv xilinx.com:interface:lmb_rtl:1.0 DLMB
  create_bd_intf_pin -mode MirroredMaster -vlnv xilinx.com:interface:lmb_rtl:1.0 ILMB
  create_bd_pin -dir I -type clk LMB_Clk
  create_bd_pin -dir I -type rst SYS_Rst

  create_bd_cell -type ip -vlnv xilinx.com:ip:lmb_v10:3.0 dlmb_v10
  create_bd_cell -type ip -vlnv xilinx.com:ip:lmb_v10:3.0 ilmb_v10
  set c [create_bd_cell -type ip -vlnv xilinx.com:ip:lmb_bram_if_cntlr:4.0 dlmb_bram_if_cntlr]
  set_property CONFIG.C_ECC {0} $c
  set c [create_bd_cell -type ip -vlnv xilinx.com:ip:lmb_bram_if_cntlr:4.0 ilmb_bram_if_cntlr]
  set_property CONFIG.C_ECC {0} $c
  set c [create_bd_cell -type ip -vlnv xilinx.com:ip:blk_mem_gen:8.4 lmb_bram]
  set_property -dict [list CONFIG.Memory_Type {True_Dual_Port_RAM} \
      CONFIG.use_bram_block {BRAM_Controller}] $c

  connect_bd_intf_net [get_bd_intf_pins dlmb_v10/LMB_M] [get_bd_intf_pins DLMB]
  connect_bd_intf_net [get_bd_intf_pins dlmb_v10/LMB_Sl_0] [get_bd_intf_pins dlmb_bram_if_cntlr/SLMB]
  connect_bd_intf_net [get_bd_intf_pins dlmb_bram_if_cntlr/BRAM_PORT] [get_bd_intf_pins lmb_bram/BRAM_PORTA]
  connect_bd_intf_net [get_bd_intf_pins ilmb_v10/LMB_M] [get_bd_intf_pins ILMB]
  connect_bd_intf_net [get_bd_intf_pins ilmb_v10/LMB_Sl_0] [get_bd_intf_pins ilmb_bram_if_cntlr/SLMB]
  connect_bd_intf_net [get_bd_intf_pins ilmb_bram_if_cntlr/BRAM_PORT] [get_bd_intf_pins lmb_bram/BRAM_PORTB]
  connect_bd_net [get_bd_pins SYS_Rst] [get_bd_pins dlmb_v10/SYS_Rst] [get_bd_pins dlmb_bram_if_cntlr/LMB_Rst] [get_bd_pins ilmb_v10/SYS_Rst] [get_bd_pins ilmb_bram_if_cntlr/LMB_Rst]
  connect_bd_net [get_bd_pins LMB_Clk] [get_bd_pins dlmb_v10/LMB_Clk] [get_bd_pins dlmb_bram_if_cntlr/LMB_Clk] [get_bd_pins ilmb_v10/LMB_Clk] [get_bd_pins ilmb_bram_if_cntlr/LMB_Clk]
  current_bd_instance $parentObj
}

#---- 根设计 ----
create_bd_design mb_ctrl
current_bd_design mb_ctrl

set clkport [create_bd_port -dir I -type clk clk_100m]
set_property CONFIG.FREQ_HZ 100000000 $clkport
set rstport [create_bd_port -dir I -type rst ext_reset_in]
set_property CONFIG.POLARITY ACTIVE_HIGH $rstport
create_bd_port -dir I uart_rxd
create_bd_port -dir O uart_txd

set mb [create_bd_cell -type ip -vlnv xilinx.com:ip:microblaze:11.0 microblaze_0]
set_property -dict [list CONFIG.C_DEBUG_ENABLED {1} CONFIG.C_D_AXI {1} \
    CONFIG.C_D_LMB {1} CONFIG.C_I_LMB {1}] $mb
create_hier_cell_microblaze_0_local_memory [current_bd_instance .] microblaze_0_local_memory
create_bd_cell -type ip -vlnv xilinx.com:ip:mdm:3.2 mdm_1

set psr [create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 rst_100m]
set xl [create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:1.1 xlconstant_1]

# 互联：2023.1 用 axi_interconnect（prj13 板测结论：SmartConnect 的 M01 AXI4-Lite
# 写转换与该自研从机在真硬件上楔死，2026-10-11 换回 axi_interconnect）
create_bd_cell -type ip -vlnv xilinx.com:ip:axi_interconnect:2.1 axi_interconnect_0
set_property -dict [list CONFIG.NUM_MI {2} CONFIG.NUM_SI {1}] [get_bd_cells axi_interconnect_0]

set u [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_uartlite:2.0 axi_uartlite_0]
set_property -dict [list CONFIG.C_BAUDRATE {115200}] $u

create_bd_cell -type module -reference relay17_ctrl_axil relay17_ctrl_axil_0
# 强制重读 RTL（PITFALLS #68：module-ref 网表缓存不随源文件失效）
catch {update_module_reference relay17_ctrl_axil_0}
puts "BD_STEP: cells created"

# ---- 接口连接 ----
connect_bd_intf_net [get_bd_intf_pins microblaze_0/M_AXI_DP] [get_bd_intf_pins axi_interconnect_0/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_interconnect_0/M00_AXI] [get_bd_intf_pins axi_uartlite_0/S_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_interconnect_0/M01_AXI] [get_bd_intf_pins relay17_ctrl_axil_0/S_AXI]
connect_bd_intf_net [get_bd_intf_pins mdm_1/MBDEBUG_0] [get_bd_intf_pins microblaze_0/DEBUG]
connect_bd_intf_net [get_bd_intf_pins microblaze_0/DLMB] [get_bd_intf_pins microblaze_0_local_memory/DLMB]
connect_bd_intf_net [get_bd_intf_pins microblaze_0/ILMB] [get_bd_intf_pins microblaze_0_local_memory/ILMB]
puts "BD_STEP: interfaces connected"

connect_bd_net [get_bd_ports uart_rxd] [get_bd_pins axi_uartlite_0/rx]
connect_bd_net [get_bd_pins axi_uartlite_0/tx] [get_bd_ports uart_txd]
connect_bd_net [get_bd_pins xlconstant_1/dout] [get_bd_pins rst_100m/dcm_locked]
connect_bd_net [get_bd_pins mdm_1/Debug_SYS_Rst] [get_bd_pins rst_100m/mb_debug_sys_rst]
connect_bd_net [get_bd_ports ext_reset_in] [get_bd_pins rst_100m/ext_reset_in]
connect_bd_net [get_bd_pins rst_100m/bus_struct_reset] [get_bd_pins microblaze_0_local_memory/SYS_Rst]
connect_bd_net [get_bd_pins rst_100m/mb_reset] [get_bd_pins microblaze_0/Reset]
connect_bd_net [get_bd_ports clk_100m] \
    [get_bd_pins microblaze_0/Clk] \
    [get_bd_pins microblaze_0_local_memory/LMB_Clk] \
    [get_bd_pins rst_100m/slowest_sync_clk] \
    [get_bd_pins mdm_1/CLK] \
    [get_bd_pins axi_interconnect_0/ACLK] \
    [get_bd_pins axi_interconnect_0/S00_ACLK] \
    [get_bd_pins axi_interconnect_0/M00_ACLK] \
    [get_bd_pins axi_interconnect_0/M01_ACLK] \
    [get_bd_pins axi_uartlite_0/s_axi_aclk] \
    [get_bd_pins relay17_ctrl_axil_0/aclk]
connect_bd_net [get_bd_pins rst_100m/peripheral_aresetn] \
    [get_bd_pins axi_interconnect_0/ARESETN] \
    [get_bd_pins axi_interconnect_0/S00_ARESETN] \
    [get_bd_pins axi_interconnect_0/M00_ARESETN] \
    [get_bd_pins axi_interconnect_0/M01_ARESETN] \
    [get_bd_pins axi_uartlite_0/s_axi_aresetn] \
    [get_bd_pins relay17_ctrl_axil_0/aresetn]
puts "BD_STEP: nets connected"

# ---- 把 AXI-Lite 从机的非 AXI 引脚全部引到顶层 ----
set ctrl_pins {
    cfg_open_ms cfg_budget_ticks cfg_guard_ticks
    cfg_run_id cfg_txn_id cfg_policy cfg_data_frames cfg_arm_bytes cfg_cmd_id cfg_scope
    cfg_arm_pulse cfg_open_pulse cfg_close_pulse cfg_reset_pulse cfg_clear_pulse
    st_ddr_ready st_link_a st_link_b st_link_c st_gate_active
    st_remain_ticks st_tick_now st_applied_tick st_applied_valid st_clock_hz
    st_free_slots st_peak_used
    st_gate_open st_gate_close st_gate_violation st_gate_reject
    st_wr_frames st_rd_frames st_drops st_bresp_err st_ddr_bytes
    st_out_frames
    evt_push evt_type evt_param evt_tick
    dbg_status0 dbg_status1
}
foreach pin $ctrl_pins {
    set p [get_bd_pins -quiet relay17_ctrl_axil_0/$pin]
    if {[llength $p] == 0} {
        puts "BD_PIN_MISS $pin"
        continue
    }
    make_bd_pins_external $p
    set bdp [get_bd_ports -quiet ${pin}_0]
    if {[llength $bdp]} { set_property name $pin $bdp }
}
puts "BD_STEP: ctrl pins externalized"

# ---- 地址映射 ----
assign_bd_address -offset 0x00000000 -range 0x00010000 -target_address_space [get_bd_addr_spaces microblaze_0/Data] [get_bd_addr_segs microblaze_0_local_memory/dlmb_bram_if_cntlr/SLMB/Mem] -force
assign_bd_address -offset 0x00000000 -range 0x00010000 -target_address_space [get_bd_addr_spaces microblaze_0/Instruction] [get_bd_addr_segs microblaze_0_local_memory/ilmb_bram_if_cntlr/SLMB/Mem] -force
assign_bd_address -offset 0x40600000 -range 0x00010000 -target_address_space [get_bd_addr_spaces microblaze_0/Data] [get_bd_addr_segs axi_uartlite_0/S_AXI/Reg] -force
set ctrl_segs [get_bd_addr_segs -quiet relay17_ctrl_axil_0/*]
if {[llength $ctrl_segs] == 0} {
    set ctrl_segs [get_bd_addr_segs -quiet -of_objects [get_bd_cells relay17_ctrl_axil_0]]
}
if {[llength $ctrl_segs] == 0} { error "BD: no address segment on relay17_ctrl_axil_0" }
puts "BD_CTRL_SEGS $ctrl_segs"
assign_bd_address -offset 0x44A00000 -range 0x00001000 -target_address_space [get_bd_addr_spaces microblaze_0/Data] $ctrl_segs -force
puts "BD_STEP: addresses assigned"

validate_bd_design
save_bd_design

set wrapper [make_wrapper -files [get_files mb_ctrl.bd] -top]
add_files -norecurse -fileset sources_1 $wrapper
puts "BD_WRAPPER $wrapper"
update_compile_order -fileset sources_1
puts "BD_DONE"
