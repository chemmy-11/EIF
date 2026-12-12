# 单元精化检查：只对自写模块做 synth_design -rtl（不含 IP，秒级~分钟级暴露语法/宽度错误）
set script_dir [file normalize [file dirname [info script]]]
set prj_root   [file normalize [file join $script_dir ..]]
set r        [file join $prj_root rtl]

read_verilog [list \
    [file join $r relay17_ddr_wr.v] \
    [file join $r relay17_ddr_rd.v] \
    [file join $r relay17_gate.v] \
    [file join $r relay17_slot_pool.v] \
    [file join $r relay17_ctrl_axil.v] \
    [file join $r relay17_snapshot_xfer.v]]

set fail 0
foreach top {relay17_ddr_wr relay17_ddr_rd relay17_gate relay17_slot_pool relay17_ctrl_axil relay17_snapshot_xfer} {
    set rc [catch {synth_design -rtl -top $top -name elab_$top -part xcku060-ffva1156-2-i} err]
    if {$rc} {
        puts "UNIT_ELAB_FAIL $top :: $err"
        incr fail
    } else {
        puts "UNIT_ELAB_OK $top"
    }
}
puts "UNIT_ELAB_DONE fails=$fail"
exit 0
