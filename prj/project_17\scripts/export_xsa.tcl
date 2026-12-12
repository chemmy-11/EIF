# =============================================================================
# export_xsa.tcl -- 从 prj17 实现结果导出固定 XSA（供 Vitis 平台/BSP）
#   前置：impl_1 已 complete（含 bitstream）
#   用法：vivado -mode batch -source export_xsa.tcl
# =============================================================================
set script_dir [file normalize [file dirname [info script]]]
set prj_root   [file normalize [file join $script_dir ..]]
set out_dir    [file join $prj_root out]
file mkdir $out_dir

open_project [file join $prj_root vivado prj17.xpr]

set st [get_property STATUS [get_runs impl_1]]
puts "XSA_IMPL_STATUS $st"
if {![string match -nocase "*complete*" $st]} {
    puts "XSA_FAILED impl_1 not complete"
    exit 1
}
open_run impl_1
set xsa [file join $out_dir prj17_mb_ctrl.xsa]
write_hw_platform -fixed -include_bit -force $xsa
puts "XSA_OK $xsa"
puts "XSA_BYTES [file size $xsa]"
exit 0
