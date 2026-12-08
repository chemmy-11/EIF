# =============================================================================
# build_impl.tcl — prj15 实现段 + 位流 + 签核报告
# 用法： vivado -mode batch -source scripts/build_impl.tcl
# 标记： IMPL_START / IMPL_OK / IMPL_FAILED / BIT_OK / BIT_FAILED
# 说明： 综合段必须先由 build_synth.tcl 跑完（本脚本不重复综合）。
# =============================================================================
set script_dir [file normalize [file dirname [info script]]]
set prj_root   [file normalize [file join $script_dir ..]]
set xpr        [file join $prj_root vivado prj15.xpr]
set out_dir    [file join $prj_root out]
file mkdir $out_dir

puts "IMPL_START [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%S]"
open_project $xpr

set synth_st [get_property STATUS [get_runs synth_1]]
puts "SYNTH_RUN_STATUS $synth_st"
if {![string match -nocase *complete* $synth_st]} {
    puts "IMPL_FAILED synth_1 not complete"
    return
}

reset_run impl_1
launch_runs impl_1 -to_step write_bitstream -jobs 8
wait_on_run impl_1
set st [get_property STATUS [get_runs impl_1]]
puts "IMPL_STATUS $st"

if {![string match -nocase *complete* $st]} {
    puts "IMPL_FAILED"
    return
}

open_run impl_1 -name impl_1

# ---- 签核报告（issue #24「构建放行」要求逐项提交）----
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

# ---- 调试探针文件（与位流成对）----
set ltx [file join $out_dir relay3_top.ltx]
write_debug_probes -force $ltx
puts "LTX_WRITTEN $ltx"

# ---- 位流拷到 out/ ----
set bit [file join $prj_root vivado prj15.runs impl_1 relay3_top.bit]
if {[file exists $bit]} {
    file copy -force $bit [file join $out_dir relay3_top.bit]
    puts "BIT_OK [file join $out_dir relay3_top.bit]"
} else {
    puts "BIT_FAILED $bit not found"
}

# ---- 时序摘要（文本，便于日志抓取；口径与 §9 一致：setup 用 -delay_type max）----
set wns [get_property SLACK [get_timing_paths -delay_type max -max_paths 1 -sort_by slack]]
set whs [get_property SLACK [get_timing_paths -delay_type min -max_paths 1 -sort_by slack]]
puts "TIMING: setup_wns=$wns hold_whs=$whs"
puts "IMPL_OK"
