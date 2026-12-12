# =============================================================================
# build_impl.tcl -- prj17 实现 + 出流 + R1 签核报告集
# -----------------------------------------------------------------------------
# 报告集对齐任务书 R1：后布线 setup/hold/pulse width、CDC -details、DRC、
# utilization、IO、clock interaction、check_timing。另写 report_clocks（钉住
# ui_clk 实际频率——prj10 文档里 300/75 MHz 两说，必须实测）。
# 标记行：IMPL_START / IMPL_STATUS / TIMING: / BIT_OK / IMPL_OK。
# =============================================================================
set script_dir [file normalize [file dirname [info script]]]
set prj_root   [file normalize [file join $script_dir ..]]
set out_dir    [file join $prj_root out]
file mkdir $out_dir

open_project [file join $prj_root vivado prj17.xpr]

set synth_st [get_property STATUS [get_runs synth_1]]
puts "SYNTH_RUN_STATUS $synth_st"
if {![string match -nocase "*complete*" $synth_st]} {
    puts "IMPL_FAILED synth_1 not complete ($synth_st)"
    exit 1
}

puts "IMPL_START [clock format [clock seconds] -format {%Y-%m-%dT%H:%M:%S}]"
reset_run impl_1
launch_runs impl_1 -to_step write_bitstream -jobs 8
wait_on_run impl_1

set st [get_property STATUS [get_runs impl_1]]
puts "IMPL_STATUS $st"
if {![string match -nocase "*complete*" $st]} {
    puts "IMPL_FAILED status=$st"
    exit 1
}

open_run impl_1

report_timing_summary   -delay_type max -max_paths 20 -file [file join $out_dir impl_timing_summary_routed.rpt]
report_timing_summary   -delay_type min -max_paths 20 -file [file join $out_dir impl_timing_summary_hold.rpt]
report_pulse_width              -file [file join $out_dir impl_pulse_width.rpt]
report_cdc -details             -file [file join $out_dir impl_cdc.rpt]
report_drc                      -file [file join $out_dir impl_drc.rpt]
report_utilization              -file [file join $out_dir impl_utilization_placed.rpt]
report_io                       -file [file join $out_dir impl_io.rpt]
report_clock_interaction        -file [file join $out_dir impl_clock_interaction.rpt]
report_clocks                   -file [file join $out_dir impl_clocks.rpt]
check_timing -verbose           -file [file join $out_dir impl_check_timing.rpt]
report_methodology              -file [file join $out_dir impl_methodology.rpt]

# 位流与调试探针（LTX 必须与本次 bit 同一次构建）
set bit [file join $prj_root vivado prj17.runs impl_1 relay17_top.bit]
set ltx [file join $out_dir relay17_top.ltx]
catch {write_debug_probes -force $ltx}
if {[file exists $bit]} {
    file copy -force $bit [file join $out_dir relay17_top.bit]
    puts "BIT_OK [file join $out_dir relay17_top.bit]"
} else {
    puts "BIT_FAILED $bit"
}

set wns [get_property SLACK [get_timing_paths -delay_type max -max_paths 1 -sort_by slack]]
set whs [get_property SLACK [get_timing_paths -delay_type min -max_paths 1 -sort_by slack]]
puts "TIMING: setup_wns=$wns hold_whs=$whs"
puts "IMPL_OK"
exit 0
