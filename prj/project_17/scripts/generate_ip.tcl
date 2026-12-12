set root [file normalize [file join [file dirname [info script]] ..]]
set part xcku060-ffva1156-2-i
if {[version -short] ne "2023.1" || [regexp {[^\x20-\x7e]} $root]} {
    error "prj17 requires Vivado 2023.1 and an ASCII checkout path"
}
create_project prj17 [file join $root out vivado] -part $part -force
set_property XPM_LIBRARIES {XPM_CDC XPM_MEMORY XPM_FIFO} [current_project]
set repo [file normalize [file join $root ../..]]
# Read board-proven parameter baselines. Generate all implementation and sim products afresh.
import_ip -files [file join $root ip ddr4_0 ddr4_0.xci]
set_property CONFIG.System_Clock No_Buffer [get_ips ddr4_0]
foreach core {aurora_64b66b_0 aurora_64b66b_1 aurora_64b66b_2} {
    import_ip -files [file join $root ip $core $core.xci]
}
create_ip -name ila -vendor xilinx.com -library ip -module_name relay_ila
set_property -dict {CONFIG.C_DATA_DEPTH 1024 CONFIG.C_NUM_OF_PROBES 5 CONFIG.C_PROBE0_WIDTH 8 CONFIG.C_PROBE1_WIDTH 64 CONFIG.C_PROBE2_WIDTH 32 CONFIG.C_PROBE3_WIDTH 8 CONFIG.C_PROBE4_WIDTH 64} [get_ips relay_ila]
generate_target all [get_ips]
report_ip_status -file [file join $root out ip_status.rpt]
open_example_project -force -dir [file join $root out mig_example] [get_ips ddr4_0]
puts PRJ17_IP_READY

