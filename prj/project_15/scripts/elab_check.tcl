# =============================================================================
# elab_check.tcl — 只做 RTL elaboration（不综合），几十秒内暴露语法/端口/连线错误
# 用法： vivado -mode batch -source scripts/elab_check.tcl
# 通过标志：日志里出现 ELAB_OK
# =============================================================================
set script_dir [file normalize [file dirname [info script]]]
set prj_root   [file normalize [file join $script_dir ..]]
set xpr        [file join $prj_root vivado prj15.xpr]

open_project $xpr
synth_design -rtl -top relay3_top -name rtl_elab
puts "ELAB_OK"
