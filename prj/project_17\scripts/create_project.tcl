# =============================================================================
# create_project.tcl -- 建 prj17（PC2 物理板 A / 中继 G2）Vivado 2023.1 工程
# -----------------------------------------------------------------------------
# 用法（纯 ASCII 路径）：
#   vivado -mode batch -source D:/fpga/as3/eif/prj/project_17/scripts/create_project.tcl
#
# 设计要点
#   · part 固定 xcku060-ffva1156-2-i
#   · RTL 按目录 glob（rtl/*.v + rtl/*/*.v），vendor 单独加
#   · 3×Aurora XCI 从 ip/ import（prj15 板证件）；DDR4 MIG 从 prj10 板证件 import，
#     生成期改 CONFIG.System_Clock=No_Buffer（prj13 create_project.tcl:33-34 同法：
#     顶层已有 init_clk 的 IBUFDS，再让 MIG 自带 IBUFDS 会双输入缓冲）
#   · MicroBlaze 控制面 BD 由 create_bd_prj17.tcl 生成（source）
#   · 顶层 relay17_top；约束 xdc/relay17_board.xdc
# =============================================================================
set script_dir [file normalize [file dirname [info script]]]
set prj_root   [file normalize [file join $script_dir ..]]
set prj_name   prj17
set prj_dir    [file join $prj_root vivado]
set part_name  xcku060-ffva1156-2-i

puts "PRJ_ROOT=$prj_root"
puts "PRJ_DIR=$prj_dir"

# ---- 0) 环境自检：路径必须纯 ASCII ----
if {[regexp {[^\x00-\x7F]} $prj_root]} {
    error "PRJ_ROOT contains non-ASCII characters: $prj_root"
}

# ---- 1) vendor 完整性（按 VENDOR.md 记录的字节数校验；只读第三方）----
array set vendor_size {
    rtl/axis_gmii_rx.v 10593
    rtl/axis_gmii_tx.v 13673
    rtl/lfsr.v         16327
    COPYING            1062
}
set vendor_dir [file join $prj_root vendor verilog-ethernet]
foreach {rel want} [array get vendor_size] {
    set p [file join $vendor_dir $rel]
    if {![file exists $p]} { error "VENDOR missing: $p" }
    set got [file size $p]
    if {$got != $want} { error "VENDOR size mismatch: $rel got $got B expected $want B" }
    puts "VENDOR_OK $rel ($got B)"
}

# ---- 2) 建工程 ----
create_project $prj_name $prj_dir -part $part_name -force
set_property XPM_LIBRARIES {XPM_CDC XPM_MEMORY XPM_FIFO} [current_project]
set_property target_language Verilog [current_project]
set_property default_lib work [current_project]

# ---- 3) 设计源：rtl/*.v + rtl/*/*.v ----
set rtl_files [concat \
    [glob -nocomplain -directory [file join $prj_root rtl] *.v] \
    [glob -nocomplain -directory [file join $prj_root rtl] */*.v]]
if {[llength $rtl_files] == 0} { error "no RTL sources" }
add_files -norecurse -fileset sources_1 $rtl_files
puts "RTL_FILES_ADDED [llength $rtl_files]"

# ---- 4) vendor 源 ----
set vendor_files {}
foreach rel {rtl/axis_gmii_rx.v rtl/axis_gmii_tx.v rtl/lfsr.v} {
    lappend vendor_files [file join $vendor_dir $rel]
}
add_files -norecurse -fileset sources_1 $vendor_files
set_property file_type {Verilog} [get_files -quiet $vendor_files]

# ---- 5) 三路 Aurora（import 板证 XCI）----
foreach n {aurora_64b66b_0 aurora_64b66b_1 aurora_64b66b_2} {
    set xci [file join $prj_root ip $n $n.xci]
    if {![file exists $xci]} { error "Aurora XCI missing: $xci" }
    import_ip -files $xci
    puts "AURORA_XCI_ADDED $xci"
}
if {[llength [get_ips -quiet {aurora_64b66b_0 aurora_64b66b_1 aurora_64b66b_2}]] != 3} {
    error "AURORA_IP_COUNT mismatch"
}

# ---- 6) DDR4 MIG（import 板证 XCI + System_Clock No_Buffer）----
set ddr_xci [file join $prj_root ip ddr4_0 ddr4_0.xci]
if {![file exists $ddr_xci]} { error "DDR4 XCI missing: $ddr_xci" }
import_ip -files $ddr_xci
set_property CONFIG.System_Clock No_Buffer [get_ips ddr4_0]
puts "DDR4_XCI_ADDED $ddr_xci"

# ---- 7) 调试核（R5 的"同次 LTX"要求本次构建带 debug core）----
#   vio_ddr : ui_clk 域（DDR/槽/门控观测）8 × 32 bit
#   vio_g2  : clk_b 域（G2 门控与倒计时）8 × 32 bit
proc make_vio {name nprobe width} {
    if {[llength [get_ips -quiet $name]] == 0} {
        create_ip -name vio -vendor xilinx.com -library ip -version 3.0 -module_name $name
    }
    set ip [get_ips $name]
    set cfg [list CONFIG.C_NUM_PROBE_IN $nprobe CONFIG.C_NUM_PROBE_OUT 0]
    for {set i 0} {$i < $nprobe} {incr i} {
        lappend cfg CONFIG.C_PROBE_IN${i}_WIDTH $width
    }
    set_property -dict $cfg $ip
    generate_target all $ip
    puts "VIO_OK $name probes=$nprobe width=$width"
}
make_vio vio_ddr 8 32
make_vio vio_g2  8 32
update_compile_order -fileset sources_1

# ---- 8) 生成所有 IP ----
set rc [catch {generate_target all [get_ips]} err]
if {$rc} { error "IP_GEN_FAILED: $err" }
puts "IP_GEN_OK"

# ---- 8) MicroBlaze 控制面 BD ----
source [file join $script_dir create_bd_prj17.tcl]

# BD 的输出产物（wrapper/synth/sim）必须显式生成，否则综合报 "target is stale"
set bd_files [get_files -quiet mb_ctrl.bd]
if {[llength $bd_files] == 0} { error "BD missing after create_bd" }
if {[catch {generate_target all $bd_files} err]} {
    error "BD_TARGET_FAILED: $err"
}
puts "BD_TARGET_OK"

# ---- 9) 约束 ----
set xdc [file join $prj_root xdc relay17_board.xdc]
if {![file exists $xdc]} { error "XDC missing: $xdc" }
add_files -norecurse -fileset constrs_1 $xdc
puts "XDC_ADDED $xdc"

# ---- 10) 顶层与综合选项 ----
set_property top relay17_top [current_fileset]
set_property STEPS.SYNTH_DESIGN.ARGS.KEEP_EQUIVALENT_REGISTERS true [get_runs synth_1]
set_property STEPS.SYNTH_DESIGN.ARGS.FLATTEN_HIERARCHY none [get_runs synth_1]
update_compile_order -fileset sources_1

puts "PROJECT_CREATED [current_project]"
puts "PROJECT_DIR   [get_property DIRECTORY [current_project]]"
puts "PART          [get_property PART [current_project]]"
puts "CREATE_PROJECT_TCL_OK"
