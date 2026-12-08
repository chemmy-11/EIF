# Finish the routed relay3_top design. The caller supplies out_dir.
# Apply the calibrated TIME-mode delay after routing to preserve the X2Y4
# clock tree used to check both edges of all GE1 inputs.
file mkdir $out_dir
set ge1_delays [get_cells -hier -filter {REF_NAME == IDELAYE3 && NAME =~ *u_rgmii_rx/*}]
if {[llength $ge1_delays] != 5} {
    error "Expected five GE1 IDELAYE3 cells in routed relay3_top"
}
set_property DELAY_VALUE 1150 $ge1_delays
foreach cell $ge1_delays {
    if {[get_property DELAY_FORMAT $cell] ne "TIME" || [get_property DELAY_VALUE $cell] != 1150} {
        error "Unexpected GE1 delay configuration in $cell"
    }
    puts "GE1_INPUT_DELAY_PS $cell 1150"
}

set wns [get_property SLACK [get_timing_paths -delay_type max -max_paths 1 -sort_by slack]]
set whs [get_property SLACK [get_timing_paths -delay_type min -max_paths 1 -sort_by slack]]
puts "TIMING: setup_wns=$wns hold_whs=$whs"
report_timing_summary -delay_type min_max -max_paths 10 -report_unconstrained \
    -file [file join $out_dir rpt_impl_timing_summary.rpt]
report_timing -delay_type max -max_paths 20 -file [file join $out_dir rpt_impl_setup_worst.rpt]
report_timing -delay_type min -max_paths 20 -file [file join $out_dir rpt_impl_hold_worst.rpt]
report_drc -file [file join $out_dir rpt_impl_drc.rpt]
report_cdc -details -file [file join $out_dir rpt_impl_cdc.rpt]
check_timing -verbose -file [file join $out_dir rpt_impl_check_timing.rpt]
report_utilization -file [file join $out_dir rpt_impl_util.rpt]
report_clock_utilization -file [file join $out_dir rpt_impl_clock_util.rpt]
report_clock_interaction -file [file join $out_dir rpt_impl_clock_interaction.rpt]
report_methodology -file [file join $out_dir rpt_impl_methodology.rpt]

# Report both edges on all five RGMII pins, separate from the global WNS.
if {[llength [get_clocks -quiet eth_txc_fwd]] != 1} {
    error "Missing forwarded GE1 TXC clock"
}
set ge_rx [get_ports {eth_rxd[*] eth_rx_ctl}]
set ge_tx [get_ports {eth_txd[*] eth_tx_ctl}]
if {[llength $ge_rx] != 5 || [llength $ge_tx] != 5} {
    error "Unexpected GE1 RGMII pin count"
}
foreach {kind delay} {setup max hold min} {
    report_timing -from $ge_rx -delay_type $delay -max_paths 20 -nworst 4 \
        -file [file join $out_dir rpt_ge1_rx_${kind}.rpt]
    report_timing -to $ge_tx -delay_type $delay -max_paths 20 -nworst 4 \
        -file [file join $out_dir rpt_ge1_tx_${kind}.rpt]
}


report_route_status -file [file join $out_dir rpt_impl_route_status.rpt]
if {$wns < 0.0 || $whs < 0.0} {
    error "Routed relay3_top still violates setup/hold (see reports)"
}
write_checkpoint -force [file join $out_dir relay3_top_routed.dcp]
write_debug_probes -force [file join $out_dir relay3_top.ltx]
write_bitstream -force [file join $out_dir relay3_top.bit]
puts "BIT_OK [file join $out_dir relay3_top.bit]"
puts "IMPL_OK"
