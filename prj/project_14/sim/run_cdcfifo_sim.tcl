set prj_root [file normalize [file join [file dirname [info script]] ..]]
set work [file join $prj_root .tmp sim_cdcfifo]
file delete -force $work; file mkdir $work; cd $work
set bin "D:/Xilinx/Vivado/2023.1/bin"
set src [list [file join $prj_root rtl prj14_cdc_fifo.v] [file join $prj_root sim tb_prj14_cdc_fifo.v]]
set rc [catch {exec [file join $bin xvlog.bat] -log xvlog.log {*}$src 2>@1} out]
if {$rc} { puts "XVLOG_FAIL: $out"; exit 1 }
set rc [catch {exec [file join $bin xelab.bat] tb_prj14_cdc_fifo -s snap -log xelab.log --timescale 1ns/1ps 2>@1} out]
if {$rc} { puts "XELAB_FAIL: $out"; exit 1 }
catch {exec [file join $bin xsim.bat] snap -R -log simulate.log 2>@1} out
set fh [open [file join $work simulate.log] r]; set txt [read $fh]; close $fh
foreach line [split $txt "\n"] {
    if {[regexp {wc sent=|\[PASS\]|\[FAIL\]|\[INFO\]|TEST_|CDC_} $line]} { puts "> [string trim $line]" }
}
puts "CDC_VERDICT: [expr {[regexp {TEST_PASS} $txt] ? {PASS} : {FAIL}}]"
