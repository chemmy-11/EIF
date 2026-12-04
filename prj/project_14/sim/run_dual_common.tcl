# =============================================================================
# run_dual_common.tcl — 双端回归的公共部分（由 run_dual_*.tcl 设置变量后 source）
# -----------------------------------------------------------------------------
# 需要的变量：DUAL_MODE（0 自检 / 1 饱和 / 2 损伤）、DUAL_FRAMES（每方向帧数）
# 判定：TEST_PASS 且无 TEST_FAIL / ERROR: / Fatal，不以进程退出码单独判定。
# =============================================================================
set prj_root [file normalize [file join [file dirname [info script]] ..]]
set work [file join $prj_root .tmp sim_dual_m${DUAL_MODE}_[clock seconds]_[pid]]
file mkdir $work
cd $work
puts "DUAL_WORK: $work"
puts "DUAL_MODE: $DUAL_MODE  DUAL_FRAMES: $DUAL_FRAMES"
puts "TCL_PATCHLEVEL: [info patchlevel]"

set bin "D:/Xilinx/Vivado/2023.1/bin"
set inc_rtl [file join $prj_root rtl]
set inc_sim [file join $prj_root sim]

# 用例参数用编译期宏下发，不用 xsim --testplusarg：
#   本机 xsim 2023.1 对 --testplusarg 解析很脆（值带空格会拆成位置参数；
#   写两个又报 ERROR: [Common 17-165] Too many positional options），
#   而 xvlog 的 -i 目录能可靠地把生成的头文件带进去。
set cfgf [open [file join $work tb_cfg.vh] w]
puts $cfgf "`ifndef P14_RUN_CFG"
puts $cfgf "`define P14_RUN_CFG"
puts $cfgf "`define DUAL_MODE $DUAL_MODE"
puts $cfgf "`define DUAL_FRAMES $DUAL_FRAMES"
if {$DUAL_MODE == 4} {
    set a2_repo D:/GSnFPipe-FPGA-PP
    if {[info exists ::env(PRJ14_A2_REPO)]} { set a2_repo $::env(PRJ14_A2_REPO) }
    if {[info exists ::env(PRJ14_PYTHON)]} {
        set py [list $::env(PRJ14_PYTHON)]
    } else {
        set interpreters [lsort -decreasing [glob -nocomplain -directory $::env(LOCALAPPDATA) Python/pythoncore-3*/python.exe]]
        if {[llength $interpreters]} {
            set py [lrange $interpreters 0 0]
        } elseif {[auto_execok python3] ne ""} {
            set py [auto_execok python3]
        } else {
            error "Set PRJ14_PYTHON to a Python 3 executable"
        }
    }
    puts [exec {*}$py [file join $prj_root sim extract_a2_replay.py] $a2_repo $work 2>@1]
    puts $cfgf "`define DUAL_REPLAY"
    puts $cfgf "`define GPP2_TX_A \"[file join $work gpp2_0.mem]\""
    puts $cfgf "`define GPP2_TX_B \"[file join $work gpp2_1.mem]\""
}
puts $cfgf "`endif"
close $cfgf
puts "TB_CFG [file join $work tb_cfg.vh]"

set src [list \
    [file join $prj_root rtl frame_slot_ram.v] \
    [file join $prj_root rtl prj14_cdc_fifo.v] \
    [file join $prj_root rtl crc32_stream.v] \
    [file join $prj_root rtl record_tx.v] \
    [file join $prj_root rtl record_rx.v] \
    [file join $prj_root rtl prj14_slot_in.v] \
    [file join $prj_root rtl prj14_slot_out.v] \
    [file join $prj_root rtl prj14_session.v] \
    [file join $prj_root rtl prj14_p2_classify.v] \
    [file join $prj_root rtl prj14_mac.v] \
    [file join $prj_root rtl prj14_snapshot.v] \
    [file join $prj_root rtl prj14_role.v] \
    [file join $prj_root rtl prj14_endpoint.v] \
    [file join $prj_root vendor verilog-ethernet rtl lfsr.v] \
    [file join $prj_root vendor verilog-ethernet rtl axis_gmii_rx.v] \
    [file join $prj_root vendor verilog-ethernet rtl axis_gmii_tx.v] \
    [file join $prj_root sim tb_gmii_traffic.v] \
    [file join $prj_root sim tb_aurora_chan.v] \
    [file join $prj_root sim tb_prj14_dual.v] ]

puts "XVLOG_START"
set rc [catch {exec [file join $bin xvlog.bat] -i $inc_rtl -i $inc_sim -i $work -log xvlog.log {*}$src 2>@1} out]
if {$rc} { puts "XVLOG_FAIL: $out"; exit 1 }
puts "XVLOG_OK"

puts "XELAB_START"
set rc [catch {exec [file join $bin xelab.bat] tb_prj14_dual -s snap -log xelab.log -O0 \
                    --timescale 1ns/1ps 2>@1} out]
if {$rc} { puts "XELAB_FAIL: $out"; exit 1 }
puts "XELAB_OK"

puts "XSIM_START [clock format [clock seconds]]"
# 坑 1：xsim 的长选项是**双横线**（--log）；写成单横线时它不报「未知选项」，
#        而是打印全部用法后退出，日志里看不到有用信息。
# 坑 2：--testplusarg 在本机 2023.1 上不可用（见上方 TB_CFG 的说明），
#        用例参数改由 tb_cfg.vh 宏下发。
set rc [catch {exec [file join $bin xsim.bat] snap -R \
                    --log simulate.log 2>@1} out]
puts "XSIM_RC=$rc"
if {$rc} { puts "XSIM_FAIL: $out" }

set logp [file join $work simulate.log]
if {![file exists $logp]} {
    puts "DUAL_VERDICT: FAIL (no simulate.log)"
    exit 1
}
set fh [open $logp r]
set txt [read $fh]
close $fh
foreach line [split $txt "\n"] {
    if {[regexp {(TEST_PASS|TEST_FAIL|\[FAIL|\[INFO|Fatal|Error:)} $line]} {
        puts "> [string trim $line]"
    }
}
if {[regexp {TEST_PASS} $txt] && ![regexp {TEST_FAIL|ERROR:|Fatal:|\[FAIL} $txt]} {
    puts "DUAL_VERDICT: PASS"
} else {
    puts "DUAL_VERDICT: FAIL"
    exit 1
}
