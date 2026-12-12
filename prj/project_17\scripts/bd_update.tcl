# bd_update.tcl -- 诊断并修复 BD 模块引用的端口同步
set script_dir [file normalize [file dirname [info script]]]
set prj_root   [file normalize [file join $script_dir ..]]
open_project [file join $prj_root vivado prj17.xpr]
open_bd_design [get_files mb_ctrl.bd]

set cell [get_bd_cells -quiet relay17_ctrl_axil_0]
puts "BD_CELL $cell"
puts "PINS_BEFORE [llength [get_bd_pins -quiet $cell/*]]"
if {[catch {update_module_reference $cell -verbose} err]} {
    puts "UPD_FAILED $err"
} else {
    puts "UPD_OK"
}
puts "PINS_AFTER [llength [get_bd_pins -quiet $cell/*]]"
set hit [get_bd_pins -quiet $cell/st_out_frames]
puts "HAS_ST_OUT_FRAMES [string length $hit]"
save_bd_design
generate_target all [get_files mb_ctrl.bd]
puts "BD_REGEN_OK"
close_project
exit 0
