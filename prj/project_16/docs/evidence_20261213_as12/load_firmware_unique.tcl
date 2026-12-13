# Deviation wrapper for prj/project_16/scripts/load_firmware.tcl
# Reason: pinned filter {name =~ "MicroBlaze*"} matches TWO targets on this bitstream
#         ("MicroBlaze Debug Module at USER2" and "MicroBlaze #0 (Running)"),
#         so `targets -set` errors out with "more than one targets found".
# This wrapper keeps every other step identical and narrows the filter to the
#         application processor only, as the work order requires
#         ("XSCT only selects the unique application MicroBlaze, avoiding the MIG calibration core").
if {$argc != 1} { error "Usage: xsct load_firmware_unique.tcl prj16_s0c1.elf" }
set elf [file normalize [lindex $argv 0]]
if {![file isfile $elf]} { error "Missing firmware $elf" }
connect -url tcp:127.0.0.1:3121
puts "TARGETS_BEFORE: [targets]"
targets -set -filter {name =~ "MicroBlaze #*"}
puts "TARGET_SELECTED: [targets]"
stop
dow $elf
con
puts "PRJ16_ELF_LOADED $elf"
