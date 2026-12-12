# =============================================================================
# build_synth.tcl -- prj17 综合 + 综合后报告（标记行供日志抓取）
# =============================================================================
set script_dir [file normalize [file dirname [info script]]]
set prj_root   [file normalize [file join $script_dir ..]]
set out_dir    [file join $prj_root out]
file mkdir $out_dir

open_project [file join $prj_root vivado prj17.xpr]

puts "SYNTH_START [clock format [clock seconds] -format {%Y-%m-%dT%H:%M:%S}]"
reset_run synth_1
launch_runs synth_1 -jobs 8
wait_on_run synth_1

set st [get_property STATUS [get_runs synth_1]]
puts "SYNTH_STATUS $st"
if {![string match -nocase "*complete*" $st]} {
    puts "SYNTH_FAILED status=$st"
    exit 1
}
open_run synth_1 -name synth_1
report_utilization        -file [file join $out_dir synth_utilization.rpt]
report_timing_summary     -delay_type max -max_paths 10 -file [file join $out_dir synth_timing_max.rpt]
report_cdc -details       -file [file join $out_dir synth_cdc.rpt]
report_drc                -file [file join $out_dir synth_drc.rpt]
puts "SYNTH_OK"
exit 0
