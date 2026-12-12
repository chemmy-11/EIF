# =============================================================================
# build_all.tcl -- prj17 一次跑完 综合 → 实现 → 出流 → R1 报告
# -----------------------------------------------------------------------------
# 单进程串起 synth_1 与 impl_1，避免"综合完成但实现基于旧网表"。
# 实现指令取 Explore：首轮后布线有 5 条 ≤99 ps 的违例（含 MIG 内部与 RGMII 输入），
# 需要更积极的布局布线；约束本身不做任何放宽（R1 要求无未解释的约束调整）。
# 标记行：BUILD_START / SYNTH_OK / IMPL_OK / BIT_OK / TIMING: / BUILD_FAILED
# =============================================================================
set script_dir [file normalize [file dirname [info script]]]
set prj_root   [file normalize [file join $script_dir ..]]
set out_dir    [file join $prj_root out]
file mkdir $out_dir

open_project [file join $prj_root vivado prj17.xpr]

# MIG PHY ??? opt_design ??????????????%TEMP% ???????
# ?? [IP_Flow 19-3805]/[Mig 66-119]/[Opt 31-306] ??????????????
# ????? ASCII ?????
if {[file exists D:/fpga/.tmp/vtmp]} { file delete -force D:/fpga/.tmp/vtmp }
file mkdir D:/fpga/.tmp/vtmp
set ::env(TEMP) {D:/fpga/.tmp/vtmp}
set ::env(TMP)  {D:/fpga/.tmp/vtmp}
puts "TEMP_SET $::env(TEMP)"

# ---- 实现指令（不改约束，只换算法）----
set_property STEPS.PLACE_DESIGN.ARGS.DIRECTIVE   {Explore} [get_runs impl_1]
set_property STEPS.PHYS_OPT_DESIGN.ARGS.DIRECTIVE {Explore} [get_runs impl_1]
set_property STEPS.ROUTE_DESIGN.ARGS.DIRECTIVE   {Explore} [get_runs impl_1]

puts "BUILD_START [clock format [clock seconds] -format {%Y-%m-%dT%H:%M:%S}]"

# ---- 综合 ----
reset_run synth_1
launch_runs synth_1 -jobs 8
wait_on_run synth_1
set st [get_property STATUS [get_runs synth_1]]
puts "SYNTH_STATUS $st"
if {![string match -nocase "*complete*" $st]} {
    puts "BUILD_FAILED synth status=$st"
    exit 1
}
open_run synth_1 -name synth_1
report_utilization    -file [file join $out_dir synth_utilization.rpt]
report_timing_summary -delay_type max -max_paths 10 -file [file join $out_dir synth_timing_max.rpt]
report_cdc -details   -file [file join $out_dir synth_cdc.rpt]
report_drc            -file [file join $out_dir synth_drc.rpt]
puts "SYNTH_OK"

# ---- 实现 ----
reset_run impl_1
launch_runs impl_1 -to_step write_bitstream -jobs 8
wait_on_run impl_1
set st [get_property STATUS [get_runs impl_1]]
puts "IMPL_STATUS $st"
if {![string match -nocase "*complete*" $st]} {
    puts "BUILD_FAILED impl status=$st"
    exit 1
}

open_run impl_1
report_timing_summary -delay_type max -max_paths 20 -file [file join $out_dir impl_timing_summary_routed.rpt]
report_timing_summary -delay_type min -max_paths 20 -file [file join $out_dir impl_timing_summary_hold.rpt]
report_pulse_width            -file [file join $out_dir impl_pulse_width.rpt]
report_cdc -details           -file [file join $out_dir impl_cdc.rpt]
report_drc                    -file [file join $out_dir impl_drc.rpt]
report_utilization            -file [file join $out_dir impl_utilization_placed.rpt]
report_io                     -file [file join $out_dir impl_io.rpt]
report_clock_interaction      -file [file join $out_dir impl_clock_interaction.rpt]
report_clocks                 -file [file join $out_dir impl_clocks.rpt]
check_timing -verbose         -file [file join $out_dir impl_check_timing.rpt]
report_methodology            -file [file join $out_dir impl_methodology.rpt]

set bit [file join $prj_root vivado prj17.runs impl_1 relay17_top.bit]
if {[file exists $bit]} {
    file copy -force $bit [file join $out_dir relay17_top.bit]
    puts "BIT_OK [file join $out_dir relay17_top.bit]"
} else {
    puts "BIT_FAILED $bit"
}
set ltx [file join $out_dir relay17_top.ltx]
if {[catch {write_debug_probes -force $ltx} err]} {
    puts "LTX_FAILED $err"
} else {
    puts "LTX_OK $ltx"
}

set wns [get_property SLACK [get_timing_paths -delay_type max -max_paths 1 -sort_by slack]]
set whs [get_property SLACK [get_timing_paths -delay_type min -max_paths 1 -sort_by slack]]
puts "TIMING: setup_wns=$wns hold_whs=$whs"
puts "IMPL_OK"
exit 0
