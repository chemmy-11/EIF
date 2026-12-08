# =============================================================================
# build_all.tcl — prj15 全流程：综合 → 布线 → GE1 延迟校核 → 签核报告 → 位流（单进程，便于脱机跑）
# 用法： vivado -mode batch -source scripts/build_all.tcl
# 标记： BUILD_START / SYNTH_OK / SYNTH_FAILED / IMPL_OK / IMPL_FAILED / BIT_OK / TIMING:
# =============================================================================
set script_dir [file normalize [file dirname [info script]]]
set prj_root   [file normalize [file join $script_dir ..]]
set xpr        [file join $prj_root vivado prj15.xpr]
set out_dir    [file join $prj_root out]
file mkdir $out_dir

puts "BUILD_START [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%S]"
open_project $xpr

# ---------------- 综合 ----------------
reset_run synth_1
launch_runs synth_1 -jobs 8
wait_on_run synth_1
set st [get_property STATUS [get_runs synth_1]]
puts "SYNTH_STATUS $st"
if {![string match -nocase *complete* $st]} {
    error "SYNTH_FAILED"
}
puts "SYNTH_OK"

# ---------------- 布线 ----------------
reset_run impl_1
launch_runs impl_1 -to_step route_design -jobs 8
wait_on_run impl_1
set st2 [get_property STATUS [get_runs impl_1]]
puts "IMPL_STATUS $st2"
if {![string match -nocase *complete* $st2]} {
    error "IMPL_FAILED"
}

open_run impl_1 -name impl_1

source [file join $script_dir finish_routed.tcl]
