# =============================================================================
# create_project.tcl — 建 prj15（v2.0 中继板 B）Vivado 工程
# -----------------------------------------------------------------------------
# 用法（纯 ASCII 路径）：
#   vivado -mode batch -source D:/fpga/FPGA_Project/EIF-master/prj/project_15/scripts/create_project.tcl
#
# 设计要点
#   · part 固定 xcku060-ffva1156-2-i（与 prj13/prj14 已签收工程一致）
#   · RTL 按目录加，不写死清单（阶段 2 增删文件不用改脚本）
#   · 三个 Aurora XCI 从 ip/ import：0=X1Y11(SFPA, _support_ext)、
#     1=X1Y9(SFPB, _support_shared)、2=X1Y10(SFPC, _support_shared)
#   · 四个 VIO（每时钟域一个）在本脚本里创建，probe 宽度与 relay3_top.v 逐条一致
#   · 不使用 DDR / MicroBlaze / UDP 栈：本版数据面只有 Aurora ×3 + GE1 MAC
# =============================================================================

set script_dir [file normalize [file dirname [info script]]]
set prj_root   [file normalize [file join $script_dir ..]]
set prj_name   prj15
set prj_dir    [file join $prj_root vivado]
set part_name  xcku060-ffva1156-2-i

puts "PRJ_ROOT=$prj_root"
puts "PRJ_DIR=$prj_dir"

# ---- 0) 环境自检：路径必须纯 ASCII ----
if {[regexp {[^\x00-\x7F]} $prj_root]} {
    error "PRJ_ROOT contains non-ASCII characters: $prj_root"
}

# ---- 1) vendor 完整性：按 VENDOR.md 记录的字节数校验 ----
array set vendor_size {
    rtl/axis_gmii_rx.v 10593
    rtl/axis_gmii_tx.v 13673
    rtl/lfsr.v         16327
    COPYING            1062
}
set vendor_dir [file join $prj_root vendor verilog-ethernet]
foreach {rel want} [array get vendor_size] {
    set p [file join $vendor_dir $rel]
    if {![file exists $p]} {
        error "VENDOR missing: $p (see vendor/verilog-ethernet/VENDOR.md)"
    }
    set got [file size $p]
    if {$got != $want} {
        error "VENDOR size mismatch: $rel got $got B, expected $want B"
    }
    puts "VENDOR_OK $rel ($got B)"
}

# ---- 2) 建工程 ----
create_project $prj_name $prj_dir -part $part_name -force
set_property XPM_LIBRARIES {XPM_CDC XPM_MEMORY XPM_FIFO} [current_project]

# ---- 3) 设计源：rtl/ 下所有 .v（含子目录）----
set rtl_files [concat \
    [glob -nocomplain -directory [file join $prj_root rtl] *.v] \
    [glob -nocomplain -directory [file join $prj_root rtl] */*.v] \
    [glob -nocomplain -directory [file join $prj_root rtl] */*/*.v]]
if {[llength $rtl_files] == 0} {
    error "no RTL sources under [file join $prj_root rtl]"
}
add_files -norecurse -fileset sources_1 $rtl_files
puts "RTL_FILES_ADDED [llength $rtl_files]"

# ---- 4) vendor 源（只读第三方）----
set vendor_files {}
foreach rel {rtl/axis_gmii_rx.v rtl/axis_gmii_tx.v rtl/lfsr.v} {
    lappend vendor_files [file join $vendor_dir $rel]
}
add_files -norecurse -fileset sources_1 $vendor_files
set_property file_type {Verilog} [get_files -quiet $vendor_files]

# ---- 5) 三个 Aurora IP ----
foreach n {aurora_64b66b_0 aurora_64b66b_1 aurora_64b66b_2} {
    set xci [file join $prj_root ip $n $n.xci]
    if {![file exists $xci]} { error "Aurora XCI missing: $xci" }
    import_ip -files $xci
    puts "AURORA_XCI_ADDED $xci"
}
set aurora_ips [get_ips -quiet {aurora_64b66b_0 aurora_64b66b_1 aurora_64b66b_2}]
if {[llength $aurora_ips] != 3} {
    error "AURORA_IP_COUNT [llength $aurora_ips] (expected 3)"
}
set rc [catch {generate_target all $aurora_ips} err]
if {$rc} { error "AURORA_GEN_FAILED: $err" } else { puts "AURORA_GEN_OK" }
update_compile_order -fileset sources_1

# ---- 6) VIO：每时钟域一个（probe 宽度与 relay3_top.v 逐条一致）----
# vio_a/vio_b/vio_c : 8 × 32 bit（sts_a/b/c）
# vio_mac           : 11 × 32 bit（sts_mac）
proc make_vio {name nprobe} {
    set ip [get_ips -quiet $name]
    if {[llength $ip] == 0} {
        create_ip -name vio -vendor xilinx.com -library ip -version 3.0 -module_name $name
        set ip [get_ips $name]
    }
    if {[llength $ip] == 0} { error "VIO create failed: $name" }
    set cfg [list CONFIG.C_NUM_PROBE_IN $nprobe CONFIG.C_NUM_PROBE_OUT 0]
    for {set i 0} {$i < $nprobe} {incr i} {
        lappend cfg CONFIG.C_PROBE_IN${i}_WIDTH 32
    }
    set_property -dict $cfg $ip
    generate_target all $ip
    puts "VIO_OK $name probes=$nprobe"
}
make_vio vio_a   8
make_vio vio_b   8
make_vio vio_c   8
make_vio vio_mac 11
update_compile_order -fileset sources_1
puts "VIO_GEN_OK"

# ---- 7) 约束 ----
set xdc [file join $prj_root xdc relay3_board.xdc]
if {![file exists $xdc]} { error "XDC missing: $xdc" }
add_files -norecurse -fileset constrs_1 $xdc
puts "XDC_ADDED $xdc"

# ---- 8) 顶层与综合选项 ----
set_property top relay3_top [current_fileset]
set_property target_language Verilog [current_project]
set_property default_lib work [current_project]
set_property STEPS.SYNTH_DESIGN.ARGS.KEEP_EQUIVALENT_REGISTERS true [get_runs synth_1]
set_property STEPS.SYNTH_DESIGN.ARGS.FLATTEN_HIERARCHY none [get_runs synth_1]

puts "PROJECT_CREATED [current_project]"
puts "PROJECT_DIR   [get_property DIRECTORY [current_project]]"
puts "PART          [get_property PART [current_project]]"
puts "CREATE_PROJECT_TCL_OK"
