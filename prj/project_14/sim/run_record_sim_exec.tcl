# =============================================================================
# run_record_sim_exec.tcl — 记录收发端到端单元仿真（绕开 launch_simulation）
# -----------------------------------------------------------------------------
# 为什么不用 launch_simulation：
#   2026-12-03 本机实测，launch_simulation 的 compile 步固定报
#     ERROR: [Common 17-180] Spawn failed: Broken pipe
#   即使 NoDefaultCurrentDirectoryInExePath 已经是 0、compile.bat 正常生成也是如此。
#   同一会话里 `exec cmd.exe /c echo` 与 `exec xvlog.bat -version` 都返回 0，
#   说明 Tcl 的 exec 通道可用，坏的是 launch_simulation 内部拉子进程的通道。
#   因此这里直接用 exec 驱动 xvlog / xelab / xsim —— 它属于 Vivado 自带工具链，
#   不是第三方替换（仍是 XSim 后端）。
#
# 判据：transcript 出现 TEST_PASS，且不出现 TEST_FAIL / [FAIL]
# =============================================================================

set script_dir [file normalize [file dirname [info script]]]
set prj_root   [file normalize [file join $script_dir ..]]
set work       [file join $prj_root .tmp sim_exec]
set bin        "D:/Xilinx/Vivado/2023.1/bin"

if {[regexp {[^\x00-\x7F]} $work]} { error "work dir non-ASCII: $work" }

file delete -force $work
file mkdir $work
cd $work

set rtl [list \
    [file join $prj_root rtl crc32_stream.v] \
    [file join $prj_root rtl record_tx.v] \
    [file join $prj_root rtl record_rx.v] \
    [file join $prj_root rtl frame_slot_ram.v]]
set tb [file join $prj_root sim tb_record_path.v]
set inc [file join $prj_root rtl]

foreach f [concat $rtl [list $tb]] {
    if {![file exists $f]} { error "missing source: $f" }
}

# ---- 1) 编译 ----
set cmd [list [file join $bin xvlog.bat] -i $inc -log xvlog.log]
foreach f $rtl { lappend cmd $f }
lappend cmd $tb
puts "XVLOG_CMD=[join $cmd { }]"
set rc [catch {exec {*}$cmd 2>@1} out]
puts "--- xvlog (rc=$rc) ---"
puts $out
if {$rc != 0} { error "xvlog failed rc=$rc" }

# ---- 2) 细化 ----
set cmd2 [list [file join $bin xelab.bat] tb_record_path -s tb_snap -log xelab.log --timescale 1ns/1ps]
puts "XELAB_CMD=[join $cmd2 { }]"
set rc [catch {exec {*}$cmd2 2>@1} out]
puts "--- xelab (rc=$rc) ---"
puts $out
if {$rc != 0} { error "xelab failed rc=$rc" }

# ---- 3) 运行到 $finish（TB 自带看门狗）----
set cmd3 [list [file join $bin xsim.bat] tb_snap -R -log simulate.log]
puts "XSIM_CMD=[join $cmd3 { }]"
set rc [catch {exec {*}$cmd3 2>@1} out]
puts "--- xsim (rc=$rc) ---"
puts $out

# ---- 4) 判定 ----
set simlog [file join $work simulate.log]
if {![file exists $simlog]} { error "simulate.log missing" }
set fh [open $simlog r]
set text [read $fh]
close $fh

set has_pass [regexp {TEST_PASS} $text]
set has_fail [regexp {TEST_FAIL|\[FAIL\]} $text]

puts "=== VERDICT pass=$has_pass fail=$has_fail ==="
if {$has_pass && !$has_fail} {
    puts "SIM_RESULT: PASS"
} else {
    puts "SIM_RESULT: FAIL"
    # 把最后 60 行打出来便于定位
    set lines [split $text "\n"]
    set n [llength $lines]
    set start [expr {$n > 60 ? $n - 60 : 0}]
    puts "--- simulate.log tail ---"
    puts [join [lrange $lines $start end] "\n"]
}
puts "SIM_EXEC_SCRIPT_DONE"
