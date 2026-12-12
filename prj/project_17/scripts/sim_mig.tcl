set root [file normalize [file join [file dirname [info script]] ..]]
set fixture [file join $root out sim_vectors]
set example [file join $root out mig_example ddr4_0_ex]
unset -nocomplain env(NoDefaultCurrentDirectoryInExePath)
open_project [file join $example ddr4_0_ex.xpr]
set_property XPM_LIBRARIES {XPM_CDC XPM_MEMORY XPM_FIFO} [current_project]
foreach file {relay_logic.sv ge_ack.sv frame_slots.sv ddr_frame_queue.sv g2.sv exchange.sv outlet.sv rx_ipv4.sv return_path.sv} {
    add_files -norecurse -fileset sim_1 [file join $root rtl $file]
}
set base [file normalize [file join $root .. project_15]]
foreach file {rtl/relay3_mac.v rtl/relay3_rewrap.v vendor/verilog-ethernet/rtl/axis_gmii_rx.v vendor/verilog-ethernet/rtl/axis_gmii_tx.v vendor/verilog-ethernet/rtl/lfsr.v} {
    add_files -norecurse -fileset sim_1 [file join $base $file]
}
add_files -norecurse -fileset sim_1 [file join $fixture tb_mig.sv]
set_property include_dirs [list $fixture [file join $root sim] [file join $example imports]] [get_filesets sim_1]
set_property top tb_mig [get_filesets sim_1]
set_property top_lib xil_defaultlib [get_filesets sim_1]
set_property -dict [list xsim.elaborate.xelab.more_options {--timescale 1ns/1ps}] [get_filesets sim_1]
set_property xsim.simulate.runtime 0ns [get_filesets sim_1]
update_compile_order -fileset sim_1
launch_simulation -scripts_only
set xdir [file join $example ddr4_0_ex.sim sim_1 behav xsim]
cd $xdir
set bin D:/Xilinx/Vivado/2023.1/bin
set env(PATH) "$bin;$env(PATH)"
foreach type {compile elaborate} {
    if {[catch {exec cmd.exe /d /c [file join $xdir $type.bat] 2>@1} output]} {
        puts $output
        error "$type failed"
    }
    puts $output
}
set f [open capture_mig.tcl w]
puts $f {log_wave /tb_mig/awvalid /tb_mig/bvalid /tb_mig/arvalid /tb_mig/rvalid /tb_mig/occupancy /tb_mig/starts /tb_mig/calibrated /tb_mig/b_tx_tvalid /tb_mig/b_tx_tlast /tb_mig/b_tx_tready /tb_mig/retired /tb_mig/remaining /tb_mig/host_done /tb_mig/host_command /tb_mig/accepted_c}
puts $f {run all}
puts $f {quit}
close $f
puts [exec [file join $bin xsim.bat] tb_mig_behav -t capture_mig.tcl --log results.log --wdb prj17_mig.wdb 2>@1]
set f [open results.log r]
set results [read $f]
close $f
if {![string match {*PRJ17_MIG_PASS*} $results] || [regexp {Fatal:|ERROR:} $results]} {
    error "MIG scoreboard failed, see $xdir/results.log"
}
puts PRJ17_MIG_SIM_FINISHED
