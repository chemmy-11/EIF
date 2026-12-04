set root [file normalize [file join [file dirname [info script]] ..]]
set work [file join $root .tmp rgmii_wire_[pid]]
file mkdir $work
cd $work
set bin D:/Xilinx/Vivado/2023.1/bin
set uni D:/Xilinx/Vivado/2023.1/data/verilog/src
set src {}
foreach p {BUFG MMCME3_ADV IDELAYCTRL IDELAYE3 IDDRE1 ODDRE1} {
    lappend src [file join $uni unisims $p.v]
}
lappend src [file join $uni glbl.v]
foreach p {lfsr axis_gmii_rx axis_gmii_tx} {
    lappend src [file join $root vendor verilog-ethernet rtl $p.v]
}
lappend src [file join $root rtl rgmii_if.v] [file join $root rtl prj14_mac.v]
lappend src [file join $root sim tb_rgmii_wire.v]
exec [file join $bin xvlog.bat] -log xvlog.log {*}$src 2>@1
exec [file join $bin xelab.bat] tb_rgmii_wire glbl -s snap --timescale 1ns/1ps -debug typical -log xelab.log 2>@1
set f [open capture.tcl w]
puts $f {log_wave -r /tb_rgmii_wire/*}
puts $f {run all}
puts $f {quit}
close $f
puts [exec [file join $bin xsim.bat] snap -t capture.tcl --log simulate.log --wdb rgmii.wdb 2>@1]
set f [open simulate.log]
set log [read $f]
close $f
if {![regexp {TEST_PASS RGMII} $log] || [regexp {Fatal:|ERROR:} $log]} { error "RGMII wire regression failed: $work" }
puts "RGMII_WIRE_PASS $work"
