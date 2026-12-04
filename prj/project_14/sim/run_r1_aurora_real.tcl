set root [file normalize [file join [file dirname [info script]] ..]]
set work [file join $root .tmp aurora_real_[pid]]
file mkdir $work
cd $work
puts "AURORA_WORK=$work"
create_project aurora_wire $work -part xcku060-ffva1156-2-i
import_ip -files [file join $root ip aurora_64b66b_0 aurora_64b66b_0.xci]
set ip [get_ips aurora_64b66b_0]
generate_target simulation $ip
add_files -norecurse [glob -directory [file join $root rtl aurora_shared] *.v]
add_files -norecurse [file join $root rtl prj14_aurora_lanes.v]
add_files -fileset sim_1 -norecurse [file join $root sim tb_aurora_framing_real.sv]
set_property top tb_aurora_framing_real [get_filesets sim_1]
set_property xsim.simulate.runtime {0ns} [get_filesets sim_1]
set_property -dict [list xsim.elaborate.xelab.more_options {--timescale 1ns/1ps}] [get_filesets sim_1]
update_compile_order -fileset sim_1
# Export the official compile order and libraries. In detached batch mode
# Vivado's automatic child-process launcher fails on this Windows host.
launch_simulation -scripts_only
set sim_dir [file join $work aurora_wire.sim sim_1 behav xsim]
cd $sim_dir
set bin D:/Xilinx/Vivado/2023.1/bin
set ::env(PATH) "$bin;$::env(PATH)"
puts [exec [file join $bin xvlog.bat] --relax -L uvm \
    -prj [file join $sim_dir tb_aurora_framing_real_vlog.prj] -log xvlog.log 2>@1]
puts [exec [file join $bin xelab.bat] --debug typical --relax --mt 2 \
    -L xil_defaultlib -L gtwizard_ultrascale_v1_7_16 -L fifo_generator_v13_2_8 \
    -L uvm -L unisims_ver -L unimacro_ver -L secureip -L xpm \
    --snapshot tb_aurora_framing_real_behav xil_defaultlib.tb_aurora_framing_real \
    xil_defaultlib.glbl --timescale 1ns/1ps -log elaborate.log 2>@1]
set f [open capture.tcl w]
puts $f {log_wave /tb_aurora_framing_real/up /tb_aurora_framing_real/sent /tb_aurora_framing_real/checked}
puts $f {run all}
puts $f {quit}
close $f
puts [exec [file join $bin xsim.bat] tb_aurora_framing_real_behav -t capture.tcl --log results.log --wdb framing.wdb 2>@1]
set sim_log [file join $sim_dir results.log]
set f [open $sim_log r]
set log [read $f]
close $f
if {![regexp {TEST_PASS REAL_AURORA} $log] || [regexp {Fatal:|ERROR:} $log]} {
    error "Real Aurora regression failed: $sim_log"
}
puts "REAL_AURORA_PASS $sim_log"
