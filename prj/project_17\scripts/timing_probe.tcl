# =============================================================================
# timing_probe.tcl -- 打开 routed DCP 取时序摘要（不重跑实现）
#   用途：实现失败/时序未收敛时定位违例路径；也用于钉住 ui_clk 实测频率。
# =============================================================================
set script_dir [file normalize [file dirname [info script]]]
set prj_root   [file normalize [file join $script_dir ..]]
set out_dir    [file join $prj_root out]
set dcp        [file join $prj_root vivado prj17.runs impl_1 relay17_top_routed.dcp]

if {![file exists $dcp]} {
    puts "PROBE_FAILED routed dcp missing: $dcp"
    exit 1
}
open_checkpoint $dcp

report_timing_summary -delay_type max -max_paths 30 -file [file join $out_dir probe_timing_max.rpt]
report_timing_summary -delay_type min -max_paths 30 -file [file join $out_dir probe_timing_min.rpt]
report_clocks -file [file join $out_dir probe_clocks.rpt]
report_timing -delay_type max -max_paths 15 -sort_by slack -file [file join $out_dir probe_worst_max.rpt]
report_timing -delay_type min -max_paths 15 -sort_by slack -file [file join $out_dir probe_worst_min.rpt]
report_clock_interaction -file [file join $out_dir probe_clock_interaction.rpt]

set wns [get_property SLACK [get_timing_paths -delay_type max -max_paths 1 -sort_by slack]]
set whs [get_property SLACK [get_timing_paths -delay_type min -max_paths 1 -sort_by slack]]
puts "PROBE_TIMING setup_wns=$wns hold_whs=$whs"

# 违例最多的时钟对（帮助定位）
foreach pair [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]] { }
close_design
puts "PROBE_DONE"
exit 0
