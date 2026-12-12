set script_dir [file normalize [file dirname [info script]]]
set prj_root   [file normalize [file join $script_dir ..]]
open_project [file join $prj_root vivado prj17.xpr]

foreach ip [get_ips] {
    puts "DIAG_IP $ip generated=[get_property IS_GENERATED $ip] synth=[get_property IS_SYNTHESIZED $ip]"
    foreach f [get_files -quiet -of_objects [get_ips $ip]] {
        puts "DIAG_IPFILE $ip -> $f"
    }
}
set co [get_files -quiet -compile_order sources -used_in synthesis]
puts "DIAG_COMPILE_ORDER_COUNT [llength $co]"
foreach f $co {
    if {[string match *aurora_64b66b_0* $f]} { puts "DIAG_CO_AURORA0 $f" }
    if {[string match *ddr4_0* $f]} { puts "DIAG_CO_DDR $f" }
}
puts "DIAG_TOP [get_property top [current_fileset]]"
puts "DIAG_DONE"
exit 0
