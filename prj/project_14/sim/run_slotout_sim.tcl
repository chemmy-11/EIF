set prj_root [file normalize [file join [file dirname [info script]] ..]]
set work [file join $prj_root .tmp sim_slotout_[clock seconds]_[pid]]
file mkdir $work; cd $work
set bin "D:/Xilinx/Vivado/2023.1/bin"
set inc [file join $prj_root rtl]
set src [list \
    [file join $prj_root rtl frame_slot_ram.v] \
    [file join $prj_root rtl prj14_cdc_fifo.v] \
    [file join $prj_root rtl prj14_slot_out.v] \
    [file join $prj_root vendor verilog-ethernet rtl lfsr.v] \
    [file join $prj_root vendor verilog-ethernet rtl axis_gmii_tx.v] \
    [file join $prj_root vendor verilog-ethernet rtl axis_gmii_rx.v] \
    [file join $prj_root rtl prj14_mac.v] \
    [file join $prj_root sim tb_prj14_slot_out.v] ]
set rc [catch {exec [file join $bin xvlog.bat] -i $inc -log xvlog.log {*}$src 2>@1} out]
if {$rc} { puts "XVLOG_FAIL: $out"; exit 1 }
set rc [catch {exec [file join $bin xelab.bat] tb_prj14_slot_out -s snap -log xelab.log --timescale 1ns/1ps 2>@1} out]
if {$rc} { puts "XELAB_FAIL: $out"; exit 1 }
set rc [catch {exec [file join $bin xsim.bat] snap -R -log simulate.log 2>@1} out]
if {$rc} { puts "XSIM_FAIL: $out"; exit 1 }
set fh [open [file join $work simulate.log] r]; set txt [read $fh]; close $fh
foreach line [split $txt "\n"] {
    if {[regexp {(PASS|FAIL|INFO|TEST_)} $line]} { puts "> [string trim $line]" }
}
puts "SLOTOUT_VERDICT: [expr {[regexp {TEST_PASS} $txt] ? {PASS} : {FAIL}}]"

if {![regexp {TEST_PASS} $txt] || [regexp {TEST_FAIL|ERROR:|Fatal:} $txt]} { exit 1 }
