set prj_root [file normalize [file join [file dirname [info script]] ..]]
set work [file join $prj_root .tmp sim_mac]
file delete -force $work; file mkdir $work; cd $work
set bin "D:/Xilinx/Vivado/2023.1/bin"
set vend [file join $prj_root vendor verilog-ethernet rtl]
set src [list \
    [file join $vend lfsr.v] \
    [file join $vend axis_gmii_rx.v] \
    [file join $vend axis_gmii_tx.v] \
    [file join $prj_root rtl prj14_mac.v] \
    [file join $prj_root sim tb_prj14_mac.v] ]
set rc [catch {exec [file join $bin xvlog.bat] -i $vend -i [file join $prj_root rtl] -log xvlog.log {*}$src 2>@1} out]
if {$rc} { puts "XVLOG_FAIL: $out"; exit 1 }
set rc [catch {exec [file join $bin xelab.bat] tb_prj14_mac -s snap -log xelab.log --timescale 1ns/1ps 2>@1} out]
if {$rc} { puts "XELAB_FAIL: $out"; exit 1 }
catch {exec [file join $bin xsim.bat] snap -R -log simulate.log 2>@1} out
set fh [open [file join $work simulate.log] r]; set txt [read $fh]; close $fh
foreach line [split $txt "\n"] {
    if {[regexp {\[PASS\]|\[FAIL\]|\[INFO\]|TEST_|MAC_|} $line]} { puts "> [string trim $line]" }
}
puts "MAC_VERDICT: [expr {[regexp {TEST_PASS} $txt] ? {PASS} : {FAIL}}]"
