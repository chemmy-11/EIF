# =============================================================================
# build_synth.tcl — prj15 综合段（只做 synth，便于快速迭代修错）
# 用法： vivado -mode batch -source scripts/build_synth.tcl
# 标记： SYNTH_START / SYNTH_OK / SYNTH_FAILED
# =============================================================================
set script_dir [file normalize [file dirname [info script]]]
set prj_root   [file normalize [file join $script_dir ..]]
set xpr        [file join $prj_root vivado prj15.xpr]
set out_dir    [file join $prj_root out]
file mkdir $out_dir

puts "SYNTH_START [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%S]"
open_project $xpr
reset_run synth_1
launch_runs synth_1 -jobs 8
wait_on_run synth_1
set st [get_property STATUS [get_runs synth_1]]
puts "SYNTH_STATUS $st"

if {[string match -nocase *complete* $st]} {
    open_run synth_1 -name synth_1
    report_utilization -file [file join $out_dir rpt_synth_util.rpt]
    report_timing_summary -delay_type max -file [file join $out_dir rpt_synth_timing.rpt]
    report_cdc -file [file join $out_dir rpt_synth_cdc.rpt]
    report_drc -file [file join $out_dir rpt_synth_drc.rpt]
    puts "SYNTH_OK"
} else {
    puts "SYNTH_FAILED"
}
