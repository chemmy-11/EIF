# Wear-free readback/snapshots, or explicit board programming through Run-Prj14Board.ps1.
proc slice {value offset width} {
    expr {($value >> $offset) & ((1 << $width) - 1)}
}

proc exactly_one {description objects} {
    if {[llength $objects] != 1} { error "$description must match exactly one object, got: $objects" }
    lindex $objects 0
}

proc find_vio {device instance} {
    set matches {}
    foreach candidate [get_hw_vios -of_objects $device] {
        set name [get_property INSTANCE_NAME $candidate]
        if {[lindex [split $name /] end] eq $instance} { lappend matches $candidate }
    }
    return [exactly_one $instance $matches]
}

proc probe {vio port fallback} {
    set probes [get_hw_probes -of_objects $vio]
    foreach wanted [list $port $fallback] {
        set matches {}
        foreach entry $probes {
            set name [lindex [split [get_property NAME $entry] /] end]
            regsub {\[[0-9]+(:[0-9]+)?\]$} $name "" name
            if {$name eq $wanted} { lappend matches $entry }
        }
        if {[llength $matches]} { return [exactly_one "$wanted on $vio" $matches] }
    }
    error "Missing $port ($fallback) on $vio"
}

proc vio_read {vio port fallback} {
    set item [probe $vio $port $fallback]
    set_property INPUT_VALUE_RADIX HEX $item
    set hex [string trim [get_property INPUT_VALUE $item]]
    regsub -nocase {^0x} $hex "" hex
    if {![regexp {^[0-9a-fA-F]+$} $hex]} { error "Invalid VIO hex value $hex on $item" }
    return [expr 0x$hex]
}

proc vio_write {vio port fallback value} {
    set item [probe $vio $port $fallback]
    set_property OUTPUT_VALUE_RADIX HEX $item
    set_property OUTPUT_VALUE $value $item
    commit_hw_vio $item
}

proc decode_fields {bank fields} {
    set offset 0
    foreach {name width} $fields {
        puts "$name=[slice $bank $offset $width]"
        incr offset $width
    }
}

proc read_bank {vio first widths aliases} {
    set bank 0
    set offset 0
    foreach width $widths alias $aliases {
        set value [vio_read $vio probe_in$first $alias]
        if {$value >= (1 << $width)} { error "Unexpected probe width at probe_in$first" }
        set bank [expr {$bank | ($value << $offset)}]
        incr first
        incr offset $width
    }
    return $bank
}

proc live_status {vio} {
    refresh_hw_vio $vio
    set live [vio_read $vio probe_in0 live_status]
    if {[slice $live 16 16] != 0xA55A} { error "Wrong or inactive config ID on $vio" }
    return $live
}

proc wait_live_status {vio} {
    for {set tries 0} {$tries < 25} {incr tries} {
        if {![catch {live_status $vio} value]} { return $value }
        after 200
    }
    error "VIO status unavailable on $vio: $value"
}

proc show_live {live} {
    set role [slice $live 9 1]
    set hs [slice $live 6 1]
    set name [lindex {A B} $role]
    set peer [expr {$hs ? [lindex {B A} $role] : "unconfirmed"}]
    puts "CONFIG=A55A role=$name peer_role=$peer enabled=[slice $live 10 1] selected=[slice $live 11 2]"
    puts "LINK channel_up=[slice $live 5 1] lane_up=[slice $live 4 1] hs=$hs hard_err=[slice $live 3 1] soft_err=[slice $live 2 1]"
}

proc capture_snapshot {aur mac} {
    set live [live_status $aur]
    if {![slice $live 7 1]} { error "Prior snapshot is pending; check MAC clock" }
    set before [vio_read $aur probe_in1 snap_aur_gen]
    set expected [expr {($before + 1) & 0xffffffff}]
    set command [expr {1 - [slice $live 13 1]}]
    vio_write $aur probe_out1 snap_cmd $command
    set ok 0
    for {set tries 0} {$tries < 25} {incr tries} {
        set live [live_status $aur]
        refresh_hw_vio $mac
        set a_gen [vio_read $aur probe_in1 snap_aur_gen]
        set m_gen [vio_read $mac probe_in0 snap_mac_gen]
        if {$a_gen == $expected && $m_gen == $expected && [slice $live 7 1]} {
            set ok 1
            break
        }
        after 200
    }
    if {!$ok} { error "Snapshot did not converge to generation $expected (AUR=$a_gen MAC=$m_gen)" }
    set am [read_bank $aur 2 {128 128 128 128} {snap_aur0 snap_aur1 snap_aur2 snap_aur3}]
    set mm [read_bank $mac 1 {160 160 160} {snap_mac0 snap_mac1 snap_mac2}]
    refresh_hw_vio $aur
    refresh_hw_vio $mac
    if {[vio_read $aur probe_in1 snap_aur_gen] != $expected ||
        [vio_read $mac probe_in0 snap_mac_gen] != $expected} {
        error "Snapshot changed during readback"
    }
    puts "SNAPSHOT generation=$expected utc=[clock format [clock seconds] -gmt 1 -format {%Y-%m-%dT%H:%M:%SZ}]"
    show_live $live
    decode_fields $mm {
        ge_rx_ok 32 ge_rx_fcs 32 ge_rx_phy 32 ge_rx_bad 32
        admitted 32 ingress_ip_bytes 64 reject_no_slot 32 reject_bad 32 reject_length 32
        ge_tx_done 32 ge_tx_underflow 32 egress_ip_bytes 64 ingress_min_free 6
    }
    decode_fields $am {
        aur_data_tx 32 aur_data_rx 32 aur_ip_tx_bytes 64 aur_ip_rx_bytes 64
        aur_crc_error 32 aur_other_record_error 32 aur_seq_gap 32 egress_no_slot 32
        session 32 session_changes 32 egress_free 6 egress_min_free 6 reserved 20
        credit_left 32 credit_received_total 32 credit_granted_total 32
    }
}

proc connect_prj14_board {action server serial ltx bit} {
    foreach file [list $bit $ltx] {
        if {![file isfile $file]} { error "Missing $file" }
    }
    open_hw_manager
    connect_hw_server -url $server
    set matches {}
    foreach item [get_hw_targets] {
        if {[lindex [split $item /] end] eq $serial} { lappend matches $item }
    }
    set target [exactly_one "cable $serial" $matches]
    current_hw_target $target
    open_hw_target
    set device [exactly_one "devices on $target" [get_hw_devices -of_objects $target]]
    if {![string match xcku060* [get_property PART $device]]} { error "Unexpected device $device" }
    current_hw_device $device
    set_property PROBES.FILE $ltx $device
    set_property FULL_PROBES.FILE $ltx $device
    if {$action eq "program"} {
        set_property PROGRAM.FILE $bit $device
        program_hw_devices $device
    }
    refresh_hw_device $device
    return [list $target $device]
}

proc board_r1 {action server serial ltx bit role} {
    if {[version -short] ne "2023.1"} { error "Use Vivado 2023.1" }
    if {![regexp {^[0-9]{12}$} $serial]} { error "Provide the exact 12-digit cable serial" }
    if {$action ni {program role status snapshot}} { error "Unknown action $action" }
    lassign [connect_prj14_board $action $server $serial $ltx $bit] target device
    set aur [find_vio $device u_vio]
    set live [wait_live_status $aur]
    switch $action {
        program { puts "PROGRAM_OK target=$target device=$device"; show_live $live }
        role {
            if {$role ni {1 2}} { error "Role must be 1 (A) or 2 (B)" }
            vio_write $aur probe_out0 role_sel $role
            for {set tries 0} {$tries < 50} {incr tries} {
                set live [live_status $aur]
                if {[slice $live 11 2] == $role && [slice $live 9 1] == $role-1 &&
                    [slice $live 8 1] && [slice $live 10 1]} {
                    puts "ROLE_OK target=$target"
                    show_live $live
                    return
                }
                after 200
            }
            error "Role $role has not committed, check link/clock/queues"
        }
        status { show_live $live }
        snapshot { capture_snapshot $aur [find_vio $device u_vio_mac] }
    }
}

if {![info exists ::prj14_mock_board]} {
    if {$argc != 6} { error "usage: -tclargs <action> <hw_server> <serial> <ltx> <bit> <role>" }
    board_r1 {*}$argv
}
