set prj_root [file normalize [file join [file dirname [info script]] ..]]
set work [file join $prj_root .tmp sim_slotram]
file delete -force $work; file mkdir $work; cd $work
set bin "D:/Xilinx/Vivado/2023.1/bin"
set inc [file join $prj_root rtl]
set src [list [file join $prj_root rtl frame_slot_ram.v] [file join $prj_root sim tb_frame_slot_ram.v]]
set rc [catch {exec [file join $bin xvlog.bat] -i $inc -log xvlog.log {*}$src 2>@1} out]
if {$rc} { puts "XVLOG_FAIL: $out"; exit 1 }
set rc [catch {exec [file join $bin xelab.bat] tb_frame_slot_ram -s snap -log xelab.log --timescale 1ns/1ps 2>@1} out]
if {$rc} { puts "XELAB_FAIL: $out"; exit 1 }
catch {exec [file join $bin xsim.bat] snap -R -log simulate.log 2>@1} out
set fh [open [file join $work simulate.log] r]; set txt [read $fh]; close $fh
foreach line [split $txt "\n"] {
  if {[regexp {TEST_PASS|TEST_FAIL|\[FAIL\]} $line]} { puts "> $line" }
}
puts "SLOTRAM_VERDICT: [expr {[regexp {TEST_PASS} $txt] ? {PASS} : {FAIL}}]"