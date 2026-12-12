set root [file normalize [file join [file dirname [info script]] ..]]
set out [file join $root out]
open_project [file join $out vivado prj17.xpr]
set_param general.maxThreads 4
if {[get_property STATUS [get_runs synth_1]] ne "synth_design Complete!"} {
    error "Expected completed synth_1"
}
set checkpoint [file join [get_property DIRECTORY [get_runs synth_1]] relay17_top.dcp]
puts "PRJ17_SYNTH_CHECKPOINT=$checkpoint"
foreach step {PLACE_DESIGN PHYS_OPT_DESIGN ROUTE_DESIGN} {
    set_property STEPS.$step.ARGS.DIRECTIVE Default [get_runs impl_1]
}
set attempt 1
while {1} {
    reset_run impl_1
    launch_runs impl_1 -to_step route_design -jobs 1
    if {![catch {wait_on_run impl_1} wait_message]} {break}
    set log [file join [get_property DIRECTORY [get_runs impl_1]] runme.log]
    set input [open $log r]
    set data [read $input]
    close $input
    file copy -force $log [file join $out retry_impl_$attempt.log]
    # Only retry a reproduced installation-file read failure from the
    # separately launched DDR4 PHY synthesis process.
    if {$attempt >= 3 || ![regexp {directory: (.+) to debug the problem} $data -> child]} {
        error $wait_message
    }
    set log [file join [string trim $child] debug_core_synth.log]
    set input [open $log r]
    set details [read $input]
    close $input
    file copy -force $log [file join $out retry_phy_$attempt.log]
    if {![regexp {couldn't read file } $details]} {error $wait_message}
    puts "PRJ17_RETRY_TRANSIENT_PHY $attempt $log"
    incr attempt
}
if {[get_property PROGRESS [get_runs impl_1]] ne "100%" ||
    ![string match {route_design Complete*} [get_property STATUS [get_runs impl_1]]]} {
    error "Route failed: [get_property STATUS [get_runs impl_1]]"
}
open_run impl_1
# Apply post-route physical optimization only for real remaining setup paths.
# Report and export the same in-memory design, including its routed DCP.
foreach directive {AggressiveExplore Explore} {
    set failing [get_timing_paths -quiet -delay_type max -max_paths 1 -slack_lesser_than 0.0]
    if {![llength $failing]} {break}
    puts "PRJ17_PHYSOPT $directive [get_property SLACK $failing]"
    phys_opt_design -directive $directive
}
source [file join $root scripts report.tcl]

