# Plain tclsh, no hardware. Safe interpreter only exposes these mocked commands.
if {[info commands open_hw_manager] ne "" || [info commands targets] ne ""} {
    error "Use plain tclsh"
}
set root [file normalize [file join [file dirname [info script]] ..]]
proc stub {op args} {
    global traceLog dna target_count device_count cpu_count
    lappend traceLog $op
    switch -- $op {
        get_hw_targets {return [lrepeat $target_count target]}
        get_hw_devices {return [lrepeat $device_count device]}
        get_property {
            if {$args ne "REGISTER.DNA device"} {error "unexpected property"}
            return $dna
        }
        targets {
            if {[lindex $args 0] ne "-set" || [lindex $args 1] ne "-filter"} {error "unsafe target selection"}
            if {$cpu_count!=1} {error "mock ambiguous CPU"}
        }
        default {return {}}
    }
}
proc mock_file {op path} {
    switch -- $op {
        normalize {return $path}
        isfile {return [expr {$path ne "missing"}]}
        default {error "unexpected file operation"}
    }
}
proc test {script args expected actions} {
    global traceLog root
    set traceLog {}
    set i [interp create -safe]
    foreach op {open_hw_manager connect_hw_server get_hw_targets open_hw_target get_hw_devices get_property set_property program_hw_devices refresh_hw_device connect targets stop dow con puts} {
        interp alias $i $op {} stub $op
    }
    interp alias $i file {} mock_file
    interp eval $i [list set args $args]
    interp eval $i [list set argv $args]
    interp eval $i [list set argc [llength $args]]
    set fh [open [file join $root scripts $script.tcl] r]
    set src [read $fh]
    close $fh
    set rc [catch {interp eval $i $src} msg]
    interp delete $i
    set actual {}
    foreach act $traceLog {
        if {$act in {set_property program_hw_devices refresh_hw_device stop dow con}} {
            lappend actual $act
        }
    }
    if {$rc!=$expected || $actual ne $actions} {error "$script unexpected rc=$rc msg=$msg actions=$actual"}
    puts "MOCK $script error=$rc actions={$actual} result={$msg}"
}
set target_count 1
set device_count 1
set cpu_count 1
set dna 40020001011829680590E285
test program_board {a.bit a.ltx} 1 {}
set dna 0x40020001012967c54470e105
set device_count 2
test program_board {a.bit a.ltx} 1 {}
set device_count 1
set target_count 2
test program_board {a.bit a.ltx} 1 {}
set target_count 1
test program_board {a.bit missing} 1 {}
test program_board {a.bit a.ltx} 0 {set_property set_property program_hw_devices refresh_hw_device}
test load_firmware {missing} 1 {}
set cpu_count 2
test load_firmware {a.elf} 1 {}
set cpu_count 1
test load_firmware {a.elf} 0 {stop dow con}
puts "PRJ17_LOADERS_MOCK_PASS cases=8 actual_board_actions=0"
