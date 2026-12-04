set prj_root [file normalize [file join [file dirname [info script]] ..]]
set work [file join $prj_root .tmp sim_loop_[clock seconds]_[pid]]
file mkdir $work; cd $work
puts "LOOP_WORK: $work"
set bin "D:/Xilinx/Vivado/2023.1/bin"
set inc [file join $prj_root rtl]
set src [list \
    [file join $prj_root rtl frame_slot_ram.v] \
    [file join $prj_root rtl prj14_cdc_fifo.v] \
    [file join $prj_root rtl crc32_stream.v] \
    [file join $prj_root rtl record_tx.v] \
    [file join $prj_root rtl record_rx.v] \
    [file join $prj_root rtl prj14_slot_in.v] \
    [file join $prj_root rtl prj14_slot_out.v] \
    [file join $prj_root sim tb_prj14_loop.v] ]
set rc [catch {exec [file join $bin xvlog.bat] -i $inc -log xvlog.log {*}$src 2>@1} out]
if {$rc} { puts "XVLOG_FAIL: $out"; exit 1 }
set rc [catch {exec [file join $bin xelab.bat] tb_prj14_loop -s snap -log xelab.log -O0 --timescale 1ns/1ps 2>@1} out]
if {$rc} { puts "XELAB_FAIL: $out"; exit 1 }
set rc [catch {exec [file join $bin xsim.bat] snap -R -log simulate.log 2>@1} out]
if {$rc} { puts "XSIM_FAIL: $out"; exit 1 }
set fh [open [file join $work simulate.log] r]; set txt [read $fh]; close $fh
foreach line [split $txt "\n"] {
    if {[regexp {(PASS|FAIL|TEST_|DIAG|\[INFO\])} $line]} { puts "> [string trim $line]" }
}
if {[regexp {TEST_PASS} $txt] && ![regexp {TEST_FAIL|ERROR:|Fatal:} $txt]} {
    puts "LOOP_VERDICT: PASS"
} else {
    puts "LOOP_VERDICT: FAIL"
    exit 1
}
