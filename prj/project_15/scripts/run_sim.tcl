# prj15 data-path regression, using the Vivado 2023.1 XSim command-line tools.
# launch_simulation's child-process bridge can fail on the lab Windows host.
set root [file normalize [file join [file dirname [info script]] ..]]
set bin [file normalize [file join $::env(XILINX_VIVADO) bin]]
set out [file join $root out]
set work [file join $out sim_exec_[clock seconds]_[pid]]
file mkdir $work
cd $work

set rtl [file join $root rtl]
set vendor [file join $root vendor verilog-ethernet rtl]
set files [list \
    [file join $rtl relay3_core.v] \
    [file join $rtl relay3_mac.v] \
    [file join $rtl relay3_beat_fifo.v] \
    [file join $rtl relay3_rx_buf.v] \
    [file join $rtl relay3_rewrap.v] \
    [file join $rtl axis_word_unpack_f.v] \
    [file join $rtl axis_word_pack.v] \
    [file join $rtl p2 ipv4_packet_extract.v] \
    [file join $vendor axis_gmii_rx.v] \
    [file join $vendor axis_gmii_tx.v] \
    [file join $vendor lfsr.v] \
    [file join $root sim tb_relay3_core.sv] \
    [file join $::env(XILINX_VIVADO) data verilog src glbl.v]]

if {$::tcl_platform(platform) eq "windows"} { set suffix .bat } else { set suffix "" }
proc run_sim_step {command} {
    puts "SIM_CMD $command"
    set failed [catch {exec {*}$command 2>@1} output]
    puts $output
    if {$failed} { error "XSim stage failed: [lindex $command 0]" }
}
file copy [file join $::env(XILINX_VIVADO) data xsim xsim.ini] $work

run_sim_step [list [file join $bin xvlog$suffix] --sv -L xpm -log xvlog.log {*}$files]
run_sim_step [list [file join $bin xelab$suffix] work.tb_relay3_core work.glbl \
    -L xpm -L unisims_ver -L secureip -s tb_relay3 -log xelab.log]
run_sim_step [list [file join $bin xsim$suffix] tb_relay3 -R -log simulate.log]

set log [open [file join $work simulate.log] r]
set transcript [read $log]
close $log
if {![regexp {SUMMARY pass=19 fail=0} $transcript] ||
    ![regexp {TB_RESULT: PASS} $transcript] ||
    [regexp {TB_RESULT: FAIL|^FAIL } $transcript]} {
    error "prj15 simulation did not pass all 19 assertions"
}
puts "SIM_DONE $work"
