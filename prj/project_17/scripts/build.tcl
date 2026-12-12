set root [file normalize [file join [file dirname [info script]] ..]]
set repo [file normalize [file join $root ../..]]
set out [file join $root out]
if {[version -short] ne "2023.1"} {error "Use Vivado 2023.1"}
# The MIG device masks are bidirectional I/Os. An output-only wrapper
# in the input PR prevented the generated port-level properties from binding.
set fh [open [file join $root rtl relay17_top.sv] r]
set top_source [read $fh]
close $fh
if {![regexp {inout\s+wire\s+\[7:0\]\s+c0_ddr4_dm_dbi_n} $top_source]} {
    error "MIG byte-mask pads must be bidirectional"
}
set source_sha [string trim [exec git -C $repo rev-parse HEAD]]
if {[string trim [exec git -C $repo status --porcelain -- prj/project_17]] ne ""} {
    error "Commit prj17 sources before starting the candidate build"
}
puts "PRJ17_SOURCE_SHA=$source_sha"
puts "PRJ17_INTERFACE_SHA=e8c38b4812712789a7d74bd81fc0cf5d81fd9513"
open_project [file join $out vivado prj17.xpr]
foreach path [glob -directory [file join $root rtl] *] {
    if {![llength [get_files -quiet $path]]} {add_files -norecurse $path}
}
set baseline [file join $repo prj project_15]
foreach path {
    rtl/relay3_mac.v rtl/relay3_rewrap.v
    rtl/aurora_shared/aurora_64b66b_0_support_ext.v
    rtl/aurora_shared/aurora_64b66b_1_support_shared.v
    rtl/aurora_shared/aurora_64b66b_2_support_shared.v
    rtl/aurora_shared/aurora_64b66b_0_support_reset_logic.v
    rtl/aurora_shared/aurora_64b66b_0_clock_module.v
    rtl/aurora_shared/aurora_64b66b_0_ultrascale_tx_userclk.v
    rtl/aurora_shared/aurora_64b66b_0_gt_common_wrapper.v
    rtl/aurora_shared/aurora_64b66b_0_gt_gthe3_common_wrapper.v
    rtl/aurora_shared/gtwizard_ultrascale_v1_7_gthe3_common.v
    vendor/verilog-ethernet/rtl/axis_gmii_rx.v
    vendor/verilog-ethernet/rtl/axis_gmii_tx.v
    vendor/verilog-ethernet/rtl/lfsr.v
} {
    set source [file join $baseline $path]
    if {![llength [get_files -quiet $source]]} {add_files -norecurse $source}
}
set xdc [file join $root xdc relay17_board.xdc]
if {![llength [get_files -quiet $xdc]]} {add_files -fileset constrs_1 -norecurse $xdc}
set_property TOP relay17_top [current_fileset]
set_property STEPS.SYNTH_DESIGN.ARGS.FLATTEN_HIERARCHY rebuilt [get_runs synth_1]
update_compile_order -fileset sources_1
set_param general.maxThreads 4
if {[get_property STATUS [get_runs synth_1]] ne "Not started"} {
    reset_run synth_1
}
launch_runs synth_1 -jobs 2
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] ne "100%" ||
    ![string match {*Complete!*} [get_property STATUS [get_runs synth_1]]]} {
    error "Synth failed: [get_property STATUS [get_runs synth_1]]"
}
close_project
source [file join $root scripts resume_route.tcl]

