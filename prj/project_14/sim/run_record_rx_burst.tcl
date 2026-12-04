set root [file normalize [file join [file dirname [info script]] ..]]
set work [file join $root .tmp sim_rx_burst_[clock seconds]_[pid]]
file mkdir $work
cd $work
puts "BURST_WORK: $work"
set bin "D:/Xilinx/Vivado/2023.1/bin"
set rtl [file join $root rtl]
if {[catch {exec [file join $bin xvlog.bat] -i $rtl -log xvlog.log [file join $rtl record_rx.v] [file join $root sim tb_record_rx_burst.v] 2>@1} out]} {
    puts "XVLOG_FAIL: $out"; exit 1
}
if {[catch {exec [file join $bin xelab.bat] tb_record_rx_burst -s burst -log xelab.log --timescale 1ns/1ps 2>@1} out]} {
    puts "XELAB_FAIL: $out"; exit 1
}
if {[catch {exec [file join $bin xsim.bat] burst -R -log simulate.log 2>@1} out]} {
    puts "XSIM_FAIL: $out"; exit 1
}
puts $out
if {![regexp {TEST_PASS} $out] || [regexp {TEST_FAIL|ERROR:|Fatal:} $out]} { exit 1 }
