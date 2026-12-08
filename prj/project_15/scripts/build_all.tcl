# =============================================================================
# build_all.tcl — prj15 全流程：综合 → 实现 → 位流 → 签核报告（单进程，便于脱机跑）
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
    puts "SYNTH_FAILED"
    return
}
puts "SYNTH_OK"

# ---------------- 实现 + 位流 ----------------
reset_run impl_1
launch_runs impl_1 -to_step write_bitstream -jobs 8
wait_on_run impl_1
set st2 [get_property STATUS [get_runs impl_1]]
puts "IMPL_STATUS $st2"
if {![string match -nocase *complete* $st2]} {
    puts "IMPL_FAILED"
    return
}

open_run impl_1 -name impl_1

# ---------------- 签核报告 ----------------
report_timing_summary -delay_type min_max -max_paths 10 -report_unconstrained \
    -file [file join $out_dir rpt_impl_timing_summary.rpt]
report_timing -delay_type max -max_paths 20 -file [file join $out_dir rpt_impl_setup_worst.rpt]
report_timing -delay_type min -max_paths 20 -file [file join $out_dir rpt_impl_hold_worst.rpt]
report_drc -file [file join $out_dir rpt_impl_drc.rpt]
report_cdc -details -file [file join $out_dir rpt_impl_cdc.rpt]
check_timing -verbose -file [file join $out_dir rpt_impl_check_timing.rpt]
report_utilization -file [file join $out_dir rpt_impl_util.rpt]
report_clock_utilization -file [file join $out_dir rpt_impl_clock_util.rpt]
report_clock_interaction -file [file join $out_dir rpt_impl_clock_interaction.rpt]
report_methodology -file [file join $out_dir rpt_impl_methodology.rpt]

# ---------------- LTX + 位流 ----------------
set ltx [file join $out_dir relay3_top.ltx]
write_debug_probes -force $ltx
puts "LTX_WRITTEN $ltx"

set bit [file join $prj_root vivado prj15.runs impl_1 relay3_top.bit]
if {[file exists $bit]} {
    file copy -force $bit [file join $out_dir relay3_top.bit]
    puts "BIT_OK [file join $out_dir relay3_top.bit]"
} else {
    puts "BIT_FAILED $bit not found"
}

# ---------------- 时序数字（口径：setup 用 -delay_type max，hold 用 min）----------------
set wns [get_property SLACK [get_timing_paths -delay_type max -max_paths 1 -sort_by slack]]
set whs [get_property SLACK [get_timing_paths -delay_type min -max_paths 1 -sort_by slack]]
puts "TIMING: setup_wns=$wns hold_whs=$whs"
puts "IMPL_OK"
