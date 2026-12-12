set root [file normalize [file join [file dirname [info script]] ..]]
open_project [file join $root out vivado prj17.xpr]
add_files -norecurse [file join $root rtl control_regs.v]
update_compile_order -fileset sources_1
if {[llength [get_files -quiet relay_control.bd]]} {
    open_bd_design [get_files relay_control.bd]
} else {
    create_bd_design -dir [file join $root out control_bd] relay_control
}

proc cpu_ip {name version instance {cfg {}}} {
    set cell [create_bd_cell -type ip -vlnv xilinx.com:ip:$name:$version $instance]
    if {[llength $cfg]} {set_property -dict $cfg $cell}
}
proc bdwire {args} {
    connect_bd_net {*}$args
}
proc interface {a b} {
    connect_bd_intf_net [get_bd_intf_pins $a] [get_bd_intf_pins $b]
}
cpu_ip microblaze 11.0 cpu {CONFIG.C_DEBUG_ENABLED 1 CONFIG.C_D_AXI 1 CONFIG.C_D_LMB 1 CONFIG.C_I_LMB 1}
cpu_ip mdm 3.2 mdm
cpu_ip proc_sys_reset 5.0 ctl_reset
cpu_ip xlconstant 1.1 const_one
cpu_ip axi_uartlite 2.0 uart {CONFIG.C_BAUDRATE 115200 CONFIG.C_DATA_BITS 8 CONFIG.C_USE_PARITY 0}
cpu_ip axi_interconnect 2.1 axi_fabric {CONFIG.NUM_MI 2 CONFIG.NUM_SI 1}
cpu_ip blk_mem_gen 8.4 ram {CONFIG.Memory_Type {True_Dual_Port_RAM} CONFIG.use_bram_block BRAM_Controller}
foreach side {i d} {
    cpu_ip lmb_v10 3.0 lmb_$side
    cpu_ip lmb_bram_if_cntlr 4.0 bram_$side {CONFIG.C_ECC 0}
    interface cpu/[string toupper $side]LMB lmb_$side/LMB_M
    interface lmb_$side/LMB_Sl_0 bram_$side/SLMB
}
interface bram_i/BRAM_PORT ram/BRAM_PORTA
interface bram_d/BRAM_PORT ram/BRAM_PORTB
interface cpu/DEBUG mdm/MBDEBUG_0
interface cpu/M_AXI_DP axi_fabric/S00_AXI
interface axi_fabric/M00_AXI uart/S_AXI
create_bd_cell -type module -reference control_regs regs
interface axi_fabric/M01_AXI regs/s_axi

set clk [create_bd_port -dir I -type clk -freq_hz 100000000 clk]
set rst [create_bd_port -dir I -type rst reset]
set_property CONFIG.POLARITY ACTIVE_HIGH $rst
set rx [create_bd_port -dir I uart_rx]
set tx [create_bd_port -dir O uart_tx]
bdwire $rx [get_bd_pins uart/rx]
bdwire $tx [get_bd_pins uart/tx]
bdwire $rst [get_bd_pins ctl_reset/ext_reset_in]
bdwire [get_bd_pins const_one/dout] [get_bd_pins ctl_reset/dcm_locked]
bdwire [get_bd_pins mdm/Debug_SYS_Rst] [get_bd_pins ctl_reset/mb_debug_sys_rst]
bdwire [get_bd_pins ctl_reset/mb_reset] [get_bd_pins cpu/Reset]
foreach pin {cpu/Clk ctl_reset/slowest_sync_clk
    lmb_i/LMB_Clk lmb_d/LMB_Clk bram_i/LMB_Clk bram_d/LMB_Clk
    axi_fabric/ACLK axi_fabric/S00_ACLK axi_fabric/M00_ACLK axi_fabric/M01_ACLK uart/s_axi_aclk regs/aclk} {
    bdwire $clk [get_bd_pins $pin]
}
foreach pin {lmb_i/SYS_Rst bram_i/LMB_Rst lmb_d/SYS_Rst bram_d/LMB_Rst} {
    bdwire [get_bd_pins ctl_reset/bus_struct_reset] [get_bd_pins $pin]
}
foreach pin {axi_fabric/ARESETN axi_fabric/S00_ARESETN axi_fabric/M00_ARESETN axi_fabric/M01_ARESETN uart/s_axi_aresetn regs/aresetn} {
    bdwire [get_bd_pins ctl_reset/peripheral_aresetn] [get_bd_pins $pin]
}
foreach pin {ready busy done response start command} {
    make_bd_pins_external [get_bd_pins regs/$pin]
    set_property name $pin [get_bd_ports ${pin}_0]
}
foreach {space segment offset range} {
    Data bram_d/SLMB/Mem 0x00000000 0x00010000
    Instruction bram_i/SLMB/Mem 0x00000000 0x00010000
    Data uart/S_AXI/Reg 0x40600000 0x00010000
} {
    assign_bd_address -force -offset $offset -range $range -target_address_space \
        [get_bd_addr_spaces cpu/$space] [get_bd_addr_segs $segment]
}
assign_bd_address -force -offset 0x44a00000 -range 0x1000 \
    -target_address_space [get_bd_addr_spaces cpu/Data] [get_bd_addr_segs regs/*]
validate_bd_design
save_bd_design
generate_target all [get_files relay_control.bd]
make_wrapper -files [get_files relay_control.bd] -top -import
update_compile_order -fileset sources_1
puts PRJ17_CONTROL_BD_READY

