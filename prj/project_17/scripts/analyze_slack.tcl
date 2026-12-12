set out [file normalize [file join [file dirname [info script]] ../out]]
open_checkpoint [file join $out routed relay17_top_routed.dcp]
set fp [open [file join $out endpoints.tsv] w]
foreach path [get_timing_paths -delay_type max -max_paths 10000 -nworst 1 -slack_lesser_than 0] {
    puts $fp "[get_property SLACK $path]\t[get_property STARTPOINT_PIN $path]\t[get_property ENDPOINT_PIN $path]"
}
close $fp
report_timing -max_paths 35 -file [file join $out negative.rpt]
puts PRJ17_NEGATIVE_PATHS_DUMPED
