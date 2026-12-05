# Use the same target validation and VIO lookup as r1.
set ::prj14_mock_board 1
source [file join [file dirname [info script]] board_r1.tcl]

proc rxcal_status {vio} {
    refresh_hw_vio $vio
    set v [vio_read $vio probe_in0 rxcal_status]
    if {[slice $v 16 16] != 0x5232} { error "r2 calibration VIO is inactive or mismatched" }
    return $v
}

proc tap_list {packed} {
    set result {}
    for {set i 0} {$i < 5} {incr i} {
        lappend result [slice $packed [expr {9 * $i}] 9]
    }
    join $result ,
}

proc show_rxcal {vio v} {
    set initial [vio_read $vio probe_in3 rxcal_default]
    set before [vio_read $vio probe_in1 rxcal_before]
    set after [vio_read $vio probe_in2 rxcal_after]
    if {$v != [rxcal_status $vio]} { error "Calibration changed during read; keep one operator per board" }
    puts "RXCAL sequence=[slice $v 8 8] ready=[slice $v 7 1] rxc_alive=[slice $v 6 1] busy=[slice $v 5 1] baseline_valid=[slice $v 4 1] error=[slice $v 0 4]"
    puts "RXCAL_TAPS lane_order=RXD0,RXD1,RXD2,RXD3,RX_CTL default=[tap_list $initial] before=[tap_list $before] after=[tap_list $after]"
    return $after
}

proc calibrate_prj14 {action server serial ltx bit role delta taps} {
    if {$action in {program role status snapshot}} {
        board_r1 $action $server $serial $ltx $bit $role
        return
    }
    if {$action ni {calstatus calread calset calrestore}} { error "Unknown action: $action" }
    lassign [connect_prj14_board $action $server $serial $ltx $bit] target device
    set vio [find_vio $device u_vio_rxcal]
    set current [rxcal_status $vio]
    if {$action eq "calstatus"} {
        show_rxcal $vio $current
        puts "RXCAL_OK target=$target action=$action"
        return
    }
    if {[slice $current 4 4] != 13} {
        show_rxcal $vio $current
        error "Wait for IDELAY ready, valid baseline, active RXC, and idle calibration"
    }
    set operation [dict get {calread 1 calset 2 calrestore 3} $action]
    set packed 0
    if {$action eq "calset"} {
        set origin [vio_read $vio probe_in3 rxcal_default]
        set values [split $taps ,]
        if {$taps ne "none" && [llength $values] != 5} {
            error "Expected five tap codes in RXD0,RXD1,RXD2,RXD3,RX_CTL order"
        }
        for {set i 0} {$i < 5} {incr i} {
            if {$taps eq "none"} {
                set value [expr {[slice $origin [expr {9*$i}] 9] + $delta}]
            } else { set value [lindex $values $i] }
            if {![string is integer -strict $value] || $value < 65 || $value > 511} {
                error "Out-of-range RX tap $i: $value (usable range 65..511); use explicit lane codes or a bounded offset"
            }
            set packed [expr {$packed | ($value << (9*$i))}]
        }
        vio_write $vio probe_out0 rxcal_taps [format %012llX $packed]
    }
    # A new Hardware Manager session may not have the previous VIO output
    # cached. Try one toggle and use the hardware completion counter as ack.
    set old_seq [slice $current 8 8]
    foreach toggle {1 0} {
        vio_write $vio probe_out1 rxcal_command [format %X [expr {2*$operation+$toggle}]]
        for {set tries 0} {$tries < 10} {incr tries} {
            after 75
            set current [rxcal_status $vio]
            if {[slice $current 8 8] != $old_seq} {
                set actual [show_rxcal $vio $current]
                if {[slice $current 0 4] != 0 || [slice $current 5 1]} {
                    error "Calibration did not complete successfully"
                }
                if {$action eq "calset" && $packed != $actual} {
                    error "Frozen readback differs from the requested tap codes"
                }
                puts "RXCAL_OK target=$target action=$action"
                return
            }
        }
        if {[slice $current 5 1]} { error "Calibration still busy; read status before retrying" }
    }
    error "No calibration completion received"
}

if {![info exists ::prj14_mock_r2]} {
    if {$argc != 8} {
        error "usage: -tclargs <action> <hw_server> <serial> <ltx> <bit> <role> <delta> <lane_codes>"
    }
    calibrate_prj14 {*}$argv
}
