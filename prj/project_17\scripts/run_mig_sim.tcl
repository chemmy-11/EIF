# =============================================================================
# run_mig_sim.tcl -- R2：真实 MIG 仿真模型 + DDR4 器件模型 全路径仿真
# -----------------------------------------------------------------------------
# 用工程内 sim_1 fileset（自动带上 ddr4_0 的仿真模型与 sources_1 设计源）
# 运行 tb_mig_path。判据行：TB_MIG_RESULT: PASS/FAIL。
# 注意：MIG 校准在仿真里较慢，run 到看门狗为止（TB 内 400 ms 超时）。
# =============================================================================
set script_dir [file normalize [file dirname [info script]]]
set prj_root   [file normalize [file join $script_dir ..]]

open_project [file join $prj_root vivado prj17.xpr]

set tb [file join $prj_root sim tb_mig_path.v]
if {![file exists $tb]} { error "TB_MIG_MISSING $tb" }
if {[llength [get_files -quiet tb_mig_path.v]] == 0} {
    add_files -fileset sim_1 $tb
}
set_property top tb_mig_path [get_filesets sim_1]
set_property -name {xsim.simulate.runtime} -value {all} -objects [get_filesets sim_1]
update_compile_order -fileset sim_1

if {[catch {launch_simulation -mode behavioral} err]} {
    puts "MIG_SIM_LAUNCH_FAILED $err"
    exit 1
}
puts "MIG_SIM_LAUNCHED"
run all
puts "MIG_SIM_DONE"
exit 0
