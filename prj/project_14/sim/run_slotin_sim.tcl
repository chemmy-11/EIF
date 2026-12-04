set prj_root [file normalize [file join [file dirname [info script]] ..]]
set work [file join $prj_root .tmp sim_slotin]
file delete -force $work; file mkdir $work; cd $work
set bin "D:/Xilinx/Vivado/2023.1/bin"
set inc [file join $prj_root rtl]
set src [list \
    [file join $prj_root rtl frame_slot_ram.v] \
    [file join $prj_root rtl prj14_cdc_fifo.v] \
    [file join $prj_root rtl prj14_slot_in.v] \
    [file join $prj_root sim tb_prj14_slot_in.v] ]
set rc [catch {exec [file join $bin xvlog.bat] -i $inc -log xvlog.log {*}$src 2>@1} out]
if {$rc} { puts "XVLOG_FAIL: $out"; exit 1 }
set rc [catch {exec [file join $bin xelab.bat] tb_prj14_slot_in -s snap -log xelab.log --timescale 1ns/1ps 2>@1} out]
if {$rc} { puts "XELAB_FAIL: $out"; exit 1 }
catch {exec [file join $bin xsim.bat] snap -R -log simulate.log 2>@1} out
set fh [open [file join $work simulate.log] r]; set txt [read $fh]; close $fh
foreach line [split $txt "\n"] {
    if {[regexp {(PASS|FAIL|INFO|TEST_|consume|write id)} $line]} { puts "> [string trim $line]" }
}
puts "SLOTIN_VERDICT: [expr {[regexp {TEST_PASS} $txt] ? {PASS} : {FAIL}}]"
