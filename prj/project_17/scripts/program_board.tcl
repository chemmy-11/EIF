# R6 only. Run with an authorized, locally connected relay board.
if {$argc != 2} {error "Usage: vivado -mode batch -source program_board.tcl -tclargs relay17_top.bit relay17_top.ltx"}
set bit [file normalize [lindex $argv 0]]
set ltx [file normalize [lindex $argv 1]]
foreach file [list $bit $ltx] {
    if {![file isfile $file]} {error "Missing deliverable $file"}
}
open_hw_manager
connect_hw_server -url localhost:3121
set targets [get_hw_targets]
if {[llength $targets] != 1} {error "Expected one local JTAG target"}
open_hw_target [lindex $targets 0]
set chips [get_hw_devices -filter {PART =~ *xcku060*}]
if {[llength $chips] != 1} {error "Expected one KU060"}
set chip [lindex $chips 0]
set dna [string toupper [string trim [get_property REGISTER.DNA $chip]]]
if {[string match 0X* $dna]} {set dna [string range $dna 2 end]}
if {$dna ne "40020001012967C54470E105"} {error "Physical relay board A DNA mismatch: $dna"}
set_property PROGRAM.FILE $bit $chip
set_property PROBES.FILE $ltx $chip
program_hw_devices $chip
refresh_hw_device $chip
puts "PRJ17_PROGRAM_OK DNA=$dna"

