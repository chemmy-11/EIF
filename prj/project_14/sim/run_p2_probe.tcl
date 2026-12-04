set prj_root [file normalize [file join [file dirname [info script]] ..]]
set work [file join $prj_root .tmp sim_p2_probe]
file delete -force $work; file mkdir $work; cd $work
set bin "D:/Xilinx/Vivado/2023.1/bin"
set src [list [file join $prj_root rtl prj14_p2_classify.v] [file join $prj_root sim tb_p2_probe.v]]
set rc [catch {exec [file join $bin xvlog.bat] -i [file join $prj_root rtl] -log xvlog.log {*}$src 2>@1} out]
if {$rc} { puts "XVLOG_FAIL: $out"; exit 1 }
set rc [catch {exec [file join $bin xelab.bat] tb_p2_probe -s snap -log xelab.log --timescale 1ns/1ps 2>@1} out]
if {$rc} { puts "XELAB_FAIL: $out"; exit 1 }
catch {exec [file join $bin xsim.bat] snap -R -log simulate.log 2>@1} out
set fh [open [file join $work simulate.log] r]; set txt [read $fh]; close $fh
foreach line [split $txt "\n"] { if {[regexp {~pos=|PROBE_DONE|c=1[4-9] |c=2[0-3] } $line]} { puts $line } }
