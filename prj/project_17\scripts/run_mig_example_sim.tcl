# =============================================================================
# run_mig_example_sim.tcl -- R2 判据之一：MIG 自带例程（PHY+控制器+DDR4 器件模型）
# -----------------------------------------------------------------------------
# 目的：证明"2023.1 生成的 MIG 仿真模型 + DDR4 器件模型"在本机可跑通真实
#       写/读往返（例程内含 traffic generator，会自检并打印 PASS/FAIL）。
# 说明：本工程的 ddr4_0 是 import_ip 进来的，不含 example_design；
#       open_example_project 会把例程展开到独立目录再仿真。
# =============================================================================
set script_dir [file normalize [file dirname [info script]]]
set prj_root   [file normalize [file join $script_dir ..]]
set ex_dir     [file join D:/fpga/.tmp mig_ex]

if {[file exists D:/fpga/.tmp/vtmp]} { file delete -force D:/fpga/.tmp/vtmp }
file mkdir D:/fpga/.tmp/vtmp
set ::env(TEMP) {D:/fpga/.tmp/vtmp}
set ::env(TMP)  {D:/fpga/.tmp/vtmp}

puts "MIGEX_START [clock format [clock seconds] -format {%Y-%m-%dT%H:%M:%S}]"
open_project [file join $prj_root vivado prj17.xpr]

if {[file exists $ex_dir]} { file delete -force $ex_dir }
file mkdir $ex_dir

if {[catch {open_example_project -force -dir $ex_dir [get_ips ddr4_0]} err]} {
    puts "MIGEX_OPEN_FAILED $err"
    exit 1
}
puts "MIGEX_PROJECT_OK $ex_dir"

# open_example_project 之后 current_project 仍是 prj17；必须显式打开例程工程，
# 否则 launch_simulation 跑的是本工程的 sim_1（实测 top=tb_mig_path）。
close_project
set ex_xpr [lindex [glob -nocomplain [file join $ex_dir * *.xpr]] 0]
if {$ex_xpr eq ""} {
    puts "MIGEX_XPR_NOT_FOUND under $ex_dir"
    exit 1
}
open_project $ex_xpr
puts "MIGEX_OPENED $ex_xpr current=[current_project]"

set sim_fs [get_filesets -quiet sim_1]
puts "MIGEX_SIM_FILESET sim_1=$sim_fs top=[expr {$sim_fs eq {} ? {NA} : [get_property TOP $sim_fs]}]"

# 例程的仿真顶层通常叫 ddr4_0_tb / example_tb
if {[catch {launch_simulation -mode behavioral} err]} {
    puts "MIGEX_LAUNCH_FAILED $err"
    exit 1
}
puts "MIGEX_LAUNCHED"
run all
puts "MIGEX_RUN_DONE"
exit 0
