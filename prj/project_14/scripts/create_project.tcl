# =============================================================================
# create_project.tcl — 建立 prj14 Vivado 工程（阶段 1 入口）
# -----------------------------------------------------------------------------
# 用法（必须在纯 ASCII 路径下运行）：
#   vivado -mode batch -source D:/FPGA/prj/project_14/scripts/create_project.tcl
#   或在已有会话里： source D:/FPGA/prj/project_14/scripts/create_project.tcl
#
# 设计要点
#   · part 固定 xcku060-ffva1156-2-i，与 prj13 已签收工程一致
#   · 源文件按目录加，不在脚本里写死清单 —— 阶段 2 增删 RTL 不用改脚本
#   · vendor 四个文件按记录字节数校验，不一致直接报错退出（不许静默用错版本）
#   · Aurora XCI 从 ip/ 目录加入，SupportLevel=0（共享逻辑在核内），
#     所以不需要 prj13 的 rtl/shared_logic/*.v
# =============================================================================

set script_dir [file normalize [file dirname [info script]]]
set prj_root   [file normalize [file join $script_dir ..]]
set prj_name   prj14
set prj_dir    [file join $prj_root vivado]
set part_name  xcku060-ffva1156-2-i

puts "PRJ_ROOT=$prj_root"
puts "PRJ_DIR=$prj_dir"

# ---- 0) 环境自检：路径必须纯 ASCII（中文路径会破坏 Vivado Tcl 的 GBK 解码）----
if {[regexp {[^\x00-\x7F]} $prj_root]} {
    error "PRJ_ROOT contains non-ASCII characters: $prj_root"
}

# ---- 1) vendor 完整性：按 VENDOR.md 记录的字节数校验 ----
# (文件名 -> 期望字节数)。SHA-256 由 scripts/verify_vendor.ps1 在 CI 里核对。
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

# ---- 3) 设计源：rtl/ 下所有 .v（含子目录）----
set rtl_files [concat \
    [glob -nocomplain -directory [file join $prj_root rtl] *.v] \
    [glob -nocomplain -directory [file join $prj_root rtl] */*.v] \
    [glob -nocomplain -directory [file join $prj_root rtl] */*/*.v]]
if {[llength $rtl_files] == 0} {
    puts "WARNING: no RTL sources under [file join $prj_root rtl] -- project created without design sources"
} else {
    add_files -norecurse -fileset sources_1 $rtl_files
    puts "RTL_FILES_ADDED [llength $rtl_files]"
}

# ---- 4) vendor 源（只读第三方）----
set vendor_files {}
foreach rel {rtl/axis_gmii_rx.v rtl/axis_gmii_tx.v rtl/lfsr.v} {
    lappend vendor_files [file join $vendor_dir $rel]
}
add_files -norecurse -fileset sources_1 $vendor_files
set_property file_type {Verilog} [get_files -quiet $vendor_files]

# ---- 5) Aurora IP ----
set xci [file join $prj_root ip aurora_64b66b_0 aurora_64b66b_0.xci]
if {![file exists $xci]} {
    error "Aurora XCI missing: $xci"
}
import_ip -files $xci
puts "AURORA_XCI_ADDED $xci"

# 生成 IP 输出并把派生文件纳入 sources_1。
# 实测：只是 add_files <xci> 的话，synth_design -rtl 会报
#   ERROR: [Synth 8-439] module 'aurora_64b66b_0' not found
# 因为 IP 的包装文件（prj14.gen/.../aurora_64b66b_0.v）还没生成/没进 fileset。
set aurora_ips [get_ips -quiet aurora_64b66b_0]
if {[llength $aurora_ips] > 0} {
    set rc [catch {generate_target all $aurora_ips} err]
    if {$rc} { error "AURORA_GEN_FAILED: $err" } else { puts "AURORA_GEN_OK" }
}
update_compile_order -fileset sources_1
puts "COMPILE_ORDER_UPDATED"

# ---- 5.5) VIO：角色配置 + 计数器观测（2026-12-04 新增，之前工程里没有 VIO）----
# 参数名在本机 IP 目录核对过：data/ip/xilinx/vio_v3_0/component.xml 里有
#   C_NUM_PROBE_IN / C_PROBE_IN<n>_WIDTH / C_NUM_PROBE_OUT / C_PROBE_OUT<n>_WIDTH
# 探针宽度必须与 rtl/prj14_top.v 里 u_vio 的接线宽度**逐条一致**，
# 否则 Vivado 会在 IP 例化处报宽度不匹配（不是静默截断）。
# 探针清单见 docs/VERIFY_prj14_vio_2026-12-04.md。
set vio_ip [get_ips -quiet vio_0]
if {[llength $vio_ip] == 0} {
    create_ip -name vio -vendor xilinx.com -library ip -version 3.0 -module_name vio_0
    set vio_ip [get_ips vio_0]
}
if {[llength $vio_ip] == 0} {
    error "VIO IP create failed"
}
set vio_cfg [list CONFIG.C_NUM_PROBE_IN 6 CONFIG.C_NUM_PROBE_OUT 2 \
                  CONFIG.C_PROBE_IN0_WIDTH 32 CONFIG.C_PROBE_IN1_WIDTH 32 \
                  CONFIG.C_PROBE_IN2_WIDTH 128 CONFIG.C_PROBE_IN3_WIDTH 128 \
                  CONFIG.C_PROBE_IN4_WIDTH 128 CONFIG.C_PROBE_IN5_WIDTH 128 \
                  CONFIG.C_PROBE_OUT0_WIDTH 2 CONFIG.C_PROBE_OUT1_WIDTH 1]
set_property -dict $vio_cfg $vio_ip
generate_target all $vio_ip

create_ip -name vio -vendor xilinx.com -library ip -version 3.0 -module_name vio_mac
set vio_mac [get_ips vio_mac]
set_property -dict [list CONFIG.C_NUM_PROBE_IN 4 CONFIG.C_NUM_PROBE_OUT 0 \
                        CONFIG.C_PROBE_IN0_WIDTH 32 CONFIG.C_PROBE_IN1_WIDTH 160 \
                        CONFIG.C_PROBE_IN2_WIDTH 160 CONFIG.C_PROBE_IN3_WIDTH 160] $vio_mac
generate_target all $vio_mac
# Calibration requests and readbacks stay in clk_init.
create_ip -name vio -vendor xilinx.com -library ip -version 3.0 -module_name vio_rxcal
set vio_rxcal [get_ips vio_rxcal]
set_property -dict [list CONFIG.C_NUM_PROBE_IN 4 CONFIG.C_NUM_PROBE_OUT 2 \
                        CONFIG.C_PROBE_IN0_WIDTH 32 CONFIG.C_PROBE_IN1_WIDTH 45 \
                        CONFIG.C_PROBE_IN2_WIDTH 45 CONFIG.C_PROBE_IN3_WIDTH 45 \
                        CONFIG.C_PROBE_OUT0_WIDTH 45 CONFIG.C_PROBE_OUT1_WIDTH 3] $vio_rxcal
generate_target all $vio_rxcal
puts "VIO_GEN_OK"
update_compile_order -fileset sources_1
puts "COMPILE_ORDER_UPDATED_VIO"

# ---- 6) 约束 ----
set xdc [file join $prj_root xdc prj14_board.xdc]
if {![file exists $xdc]} {
    error "XDC missing: $xdc"
}
add_files -norecurse -fileset constrs_1 $xdc
puts "XDC_ADDED $xdc"

# ---- 6.5) Aurora IP 的生成目录（实测结论，不需要手工干预）----
# 从 prj13 拷来的 XCI 里 gen_directory/OUTPUTDIR 写的是 ../../../../prj13.gen/...，
# 实测该相对路径解析到 D:/FPGA/prj13.gen（不存在）。但 Vivado 自己在 add_files 时
# 就会发现 XCI 换了位置并改到本工程本地，日志给出：
#   WARNING: [Vivado 12-13650] The IP file ... has been moved from its original
#   location, as a result the outputs for this IP will now be generated in
#   'd:/FPGA/prj/project_14/vivado/prj14.gen/sources_1/ip/aurora_64b66b_0'
# 所以**不要**用 set_property IP_OUTPUT_DIR 去改：2023.1 实测该属性只读，
# 会报 [Common 17-107] Cannot change read-only property，并让脚本中途退出。
# 本轮已把 XCI 内那两处悬空相对路径改成 ../../vivado/prj14.gen/... 作为无害的对齐。

# ---- 7) 顶层与综合选项 ----
# prj14_top 尚未写出时不要 set_property top（会对不存在的模块报警），用存在性守卫
if {[llength $rtl_files] > 0} {
    if {[llength [get_files -quiet -filter {NAME =~ *prj14_top.v}]] > 0} {
        set_property top prj14_top [current_fileset]
        puts "TOP_SET prj14_top"
    } else {
        puts "TOP_SKIPPED prj14_top.v not present yet"
    }
}
set_property target_language Verilog [current_project]
set_property default_lib work [current_project]
# 综合里保留层次，便于 XDC 用 -hier 引脚匹配与 IO 报告定位
set_property STEPS.SYNTH_DESIGN.ARGS.KEEP_EQUIVALENT_REGISTERS true [get_runs synth_1]
set_property STEPS.SYNTH_DESIGN.ARGS.FLATTEN_HIERARCHY none [get_runs synth_1]

puts "PROJECT_CREATED [current_project]"
puts "PROJECT_DIR   [get_property DIRECTORY [current_project]]"
puts "PART          [get_property PART [current_project]]"
puts "CREATE_PROJECT_TCL_OK"
