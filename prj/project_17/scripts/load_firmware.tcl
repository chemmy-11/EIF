# R6 only. Run after verified program_board.tcl and DDR calibration.
if {$argc != 1} {error "Usage: xsct load_firmware.tcl prj17_s0c1.elf"}
set elf [file normalize [lindex $argv 0]]
if {![file isfile $elf]} {error "Missing firmware $elf"}
connect -url tcp:127.0.0.1:3121
# -set rejects ambiguous filters. Keep other JTAG boards disconnected on PC2.
targets -set -filter {name =~ "MicroBlaze*"}
stop
dow $elf
con
puts "PRJ17_ELF_LOADED $elf"

