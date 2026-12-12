set root [file normalize [file join [file dirname [info script]] ..]]
set kit [file join $root out routed]
file mkdir $kit
report_timing_summary -delay_type min_max -check_timing_verbose -report_unconstrained -file [file join $kit timing.rpt]
report_pulse_width -file [file join $kit pulse_width.rpt]
report_cdc -details -file [file join $kit cdc.rpt]
report_drc -file [file join $kit drc.rpt]
report_utilization -file [file join $kit utilization.rpt]
report_io -file [file join $kit io.rpt]
report_clocks -file [file join $kit clocks.rpt]
report_clock_interaction -file [file join $kit clock_interaction.rpt]
report_methodology -file [file join $kit methodology.rpt]
report_ip_status -file [file join $kit ip_status.rpt]
# Check the physical top-level I/O after XDC/IP scoping and route.
set ports [open [file join $kit board_bindings.rpt] w]
foreach type {GTHE3_CHANNEL GTHE3_COMMON IDELAYE3} {
    foreach cell [lsort [get_cells -quiet -hier -filter "REF_NAME == $type"]] {
        puts $ports "$type [get_property LOC $cell] $cell"
    }
}
foreach pin [lsort [get_ports {c0_ddr4_dm_dbi_n[*] eth_* uart_* sfp*}]] {
    puts $ports "[get_property NAME $pin] [get_property DIRECTION $pin] [get_property PACKAGE_PIN $pin] [get_property IOSTANDARD $pin]"
}
close $ports
report_bus_skew -file [file join $kit bus_skew.rpt]
report_route_status -file [file join $kit route_status.rpt]
check_timing -verbose -file [file join $kit check_timing.rpt]
write_checkpoint -force [file join $kit relay17_top_routed.dcp]
write_debug_probes -force [file join $kit relay17_top.ltx]
write_mem_info -force [file join $kit relay17_top.mmi]
# -include_bit locates the binary in the implementation run directory.
set bit [file join [get_property DIRECTORY [get_runs impl_1]] relay17_top.bit]
write_bitstream -force $bit
file copy -force $bit [file join $kit relay17_top.bit]
write_hw_platform -include_bit -fixed -force [file join $kit relay17_top.xsa]
puts PRJ17_BIT_WRITTEN

