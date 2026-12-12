# =============================================================================
# elab_check.tcl -- 快速 RTL 详细检查（不跑综合，几十秒~几分钟暴露端口/连线错误）
#   用法：vivado -mode batch -source elab_check.tcl
# =============================================================================
set script_dir [file normalize [file dirname [info script]]]
set prj_root   [file normalize [file join $script_dir ..]]
set xpr        [file join $prj_root vivado prj17.xpr]

if {![file exists $xpr]} { error "ELAB_FAILED xpr missing: $xpr" }
open_project $xpr

# BD 输出产物必须先生成，否则综合报 'target is stale'
set bd_files [get_files -quiet mb_ctrl.bd]
if {[llength $bd_files]} {
    if {[catch {generate_target all $bd_files} err]} {
        puts "BD_TARGET_FAILED $err"
        exit 1
    }
    puts "BD_TARGET_OK"
}

set rc [catch {synth_design -rtl -top relay17_top -name rtl_elab} err]
if {$rc} {
    puts "ELAB_FAILED $err"
    exit 1
}
puts "ELAB_OK"
close_project
exit 0
