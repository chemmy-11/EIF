set prj_root [file normalize [file join [file dirname [info script]] ..]]
set work [file join $prj_root .tmp sim_ddr_pair]
file delete -force $work; file mkdir $work; cd $work
set bin "D:/Xilinx/Vivado/2023.1/bin"
set uni "D:/Xilinx/Vivado/2023.1/data/verilog/src"
set src [list [file join $uni unisims IDDRE1.v] [file join $uni unisims ODDRE1.v] \
              [file join $uni glbl.v] [file join $prj_root sim tb_ddr_pair.v]]
set rc [catch {exec [file join $bin xvlog.bat] -i $uni -log xvlog.log {*}$src 2>@1} out]
if {$rc} { puts "XVLOG_FAIL: $out"; exit 1 }
set rc [catch {exec [file join $bin xelab.bat] tb_ddr_pair glbl -s snap -log xelab.log --timescale 1ns/1ps 2>@1} out]
if {$rc} { puts "XELAB_FAIL: $out"; exit 1 }
catch {exec [file join $bin xsim.bat] snap -R -log simulate.log 2>@1} out
set fh [open [file join $work simulate.log] r]; set txt [read $fh]; close $fh
foreach line [split $txt "\n"] {
    if {[regexp {shift=|observed|bpat|PAIR_|Error} $line]} { puts "> [string trim $line]" }
}
puts "DDR_PAIR_VERDICT: [expr {[regexp {PAIR_PASS} $txt] ? {PASS} : {FAIL}}]"
