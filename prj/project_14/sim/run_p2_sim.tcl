set prj_root [file normalize [file join [file dirname [info script]] ..]]
set work [file join $prj_root .tmp sim_p2]
file delete -force $work; file mkdir $work; cd $work
set bin "D:/Xilinx/Vivado/2023.1/bin"
set src [list \
    [file join $prj_root rtl prj14_p2_classify.v] \
    [file join $prj_root sim tb_prj14_p2_classify.v] ]
set rc [catch {exec [file join $bin xvlog.bat] -i [file join $prj_root rtl] -log xvlog.log {*}$src 2>@1} out]
if {$rc} { puts "XVLOG_FAIL: $out"; exit 1 }
set rc [catch {exec [file join $bin xelab.bat] tb_prj14_p2_classify -s snap -log xelab.log --timescale 1ns/1ps 2>@1} out]
if {$rc} { puts "XELAB_FAIL: $out"; exit 1 }
catch {exec [file join $bin xsim.bat] snap -R -log simulate.log 2>@1} out
set fh [open [file join $work simulate.log] r]; set txt [read $fh]; close $fh
foreach line [split $txt "\n"] {
    if {[regexp {\[PASS\]|\[FAIL\]|\[INFO\]|\[T[0-9]|TEST_|P2_} $line]} { puts "> [string trim $line]" }
}
puts "P2_VERDICT: [expr {[regexp {TEST_PASS} $txt] ? {PASS} : {FAIL}}]"
