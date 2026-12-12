if {$argc != 2} {error "Usage: xsct export_bsp.tcl relay17_top.xsa output_dir"}
set xsa [file normalize [lindex $argv 0]]
set out [file normalize [lindex $argv 1]]
hsi::open_hw_design $xsa
set matching {}
foreach ip [hsi::get_cells -hier -filter {IP_TYPE == PROCESSOR}] {
    if {[string match */cpu $ip] || $ip eq "cpu"} {lappend matching $ip}
}
if {[llength $matching] != 1} {error "Expected one application CPU in XSA: $matching"}
set cpu [lindex $matching 0]
hsi::create_sw_design source_bsp -proc $cpu -os standalone
hsi::generate_bsp -dir $out
puts "PRJ17_BSP_GENERATED $cpu $out"

