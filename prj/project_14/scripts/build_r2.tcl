# =============================================================================
# build_r2.tcl - 重综合 + 插入 ILA + 实现 + 位流 + 调试探针文件
# -----------------------------------------------------------------------------
# checkpoint 式流程（run_* 工具不覆盖带调试核插入的实现）：
#   reset_run synth_1 -> launch -> open_run -> create_debug_core -> connect
#   -> opt_design -debug_log -> place -> route -> write_bitstream -> write_debug_probes
#
# 为什么必须在综合后用 create_debug_core：
#   `mark_debug` 只保证网络在综合后**保留名字**，并不自动插入 ILA 核。
#   要产出 .ltx，必须显式建核并连接。因此先重综合（RTL 里已加 mark_debug），
#   再在同一会话里做完实现与位流。
#
# 2023.1 实测：ILA 的 C_DATA_DEPTH 最小合法值是 1024（512 会报 [Vivado 12-206]）。
#
# Keep ASCII-only.
# =============================================================================
set prj_root [file normalize [file join [file dirname [info script]] ..]]
set out [file join $prj_root out r2]
if {[file exists [file join $out prj14_r2.bit]]} {
    error "Existing candidate at $out; retain it before starting another build"
}
file mkdir $out
if {[version -short] ne "2023.1"} { error "Vivado 2023.1 is required" }
puts "BUILD_START [clock format [clock seconds]]"
source [file join $prj_root scripts create_project.tcl]

# ---------- 1) 重综合 ----------
# 复位**所有** run，不只是 synth_1。上一次被中断的构建会把 IP 的 OOC 综合 run
# （aurora_64b66b_0_synth_1 / vio_0_synth_1）留在失败态，而 synth_1 依赖它们：
#   ERROR: [Common 17-70] Application Exception: Failed to launch run 'synth_1'
#   due to failures in the following run(s): aurora_64b66b_0_synth_1 vio_0_synth_1
# 只 reset synth_1 时这两个不会被清掉，launch 仍然失败（2026-12-04 实测）。
foreach r [get_runs] {
    if {[catch {reset_run $r} err]} {
        puts "RESET_SKIP $r :: $err"
    } else {
        puts "RESET_OK $r"
    }
}
set rc [catch {launch_runs synth_1 -jobs 8} err]
if {$rc} { puts "BUILD_FAILED synth_launch: $err"; exit 1 }
wait_on_run synth_1
set sst [get_property STATUS [get_runs synth_1]]
puts "SYNTH_STATUS=$sst"
if {![string match "*Complete*" $sst]} { puts "BUILD_FAILED synth=$sst"; exit 1 }

# ---------- 2) 打开综合结果，插入 ILA ----------
open_run synth_1 -name build_r2

# eth_txc_fwd 必须在综合后的网表上真的存在。
# xdc/prj14_board.xdc:155-183 记录过三次写法的实测：-source 指向 *u_oddr_txc/C
# 时 get_pins 匹配 0 个、时钟压根没建出来，而下面 4 条 set_output_delay 会**静默**
# 失去对象 —— 这类错误 xdc_lint（纯文本）发现不了，只能在网表上核对。
if {[llength [get_clocks -quiet eth_txc_fwd]] == 0} {
    puts "CLOCK_MISSING eth_txc_fwd"
    puts "BUILD_FAILED clock_missing_eth_txc_fwd"
    exit 1
}
puts "ETH_TXC_FWD_OK period=[get_property PERIOD [get_clocks eth_txc_fwd]]"
set txc_pins [get_pins -quiet -hier -filter {NAME =~ *u_oddr_txc/CLKDIV}]
if {[llength $txc_pins] != 1} { error "Expected one TXC forwarded clock source" }
set txc [get_clocks eth_txc_fwd]
set master [get_property MASTER_CLOCK $txc]
if {$master ne "eth_rxc" || abs([get_property PERIOD $txc]-8.0) > 0.001} {
    error "TXC does not follow its 125 MHz ODDRE1 clock"
}
set wave [get_property WAVEFORM $txc]
puts "TXC_SOURCE=$txc_pins MASTER=$master WAVEFORM=$wave"
if {$wave ne [get_property WAVEFORM [get_clocks $master]]} {
    error "TXC phase differs from its ODDRE1 clock"
}

# Gray pointers cross through corresponding first-stage ASYNC_REG registers.
# Bound bit-to-bit skew below the fastest source cycle (6.4 ns).
foreach slot {u_slot_in u_slot_out} {
    foreach fifo {u_desc_fifo u_rel_fifo} {
        set prefix u_ep/$slot/$fifo
        foreach {src dst} {wgray wgray_r1 rgray rgray_w1} {
            set launch [get_cells -quiet -hier -filter [format {NAME =~ %s/%s_reg*} $prefix $src]]
            set capture [get_cells -quiet -hier -filter [format {NAME =~ %s/%s_reg*} $prefix $dst]]
            if {[llength $launch] != 6 || [llength $capture] != 6} {
                error "Unexpected Gray-pointer width for $prefix $src"
            }
            set_bus_skew -from $launch -to $capture 5.0
        }
    }
}

create_debug_core u_ila_0 ila
set_property C_DATA_DEPTH 1024 [get_debug_cores u_ila_0]
set_property C_TRIGIN_EN  false [get_debug_cores u_ila_0]
set_property C_TRIGOUT_EN false [get_debug_cores u_ila_0]
set_property C_ADV_TRIGGER false [get_debug_cores u_ila_0]
set_property C_INPUT_PIPE_STAGES 1 [get_debug_cores u_ila_0]
set_property ALL_PROBE_SAME_MU true [get_debug_cores u_ila_0]

# 坑 1：create_debug_port 的返回值在本版本是 u_ila_0/probe1（1 基编号），
#        不是 probe0。按 probe0 去 set_property 作用在空对象上**不报错**，
#        随后 connect_debug_port 拿到空网络表才报
#        ERROR: [Common 17-162] Invalid option value specified for '-nets'
#        所以必须用返回值持有端口对象，不靠名字猜。
# 坑 2：64 位总线在综合后网名不一定是 tx_tdata（实测 get_nets tx_tdata 为空，
#        而 tx_tvalid 存在）。用 -hier 名称过滤去找，找不到就跳过该探测点，
#        不要因此让整次构建失败。
# 位宽必须从**实际接上的网络**推导，不能手写：
#   实测把 probe 声明成 37 位、而 cur_session（正好 32 位）没匹配上时，
#   只有 5 位接上，opt_design 报
#   ERROR: [Chipscope 16-213] The debug port 'u_ila_0/probe2' has 32 unconnected
#   channels (bits).
proc add_probe {nets} {
    if {[llength $nets] == 0} { puts "PROBE_SKIPPED (no matching net)"; return 0 }
    set w 0
    foreach n $nets {
        set rc [catch {set bw [get_property WIDTH $n]} err]
        if {$rc || $bw eq ""} { set bw 1 }
        set w [expr {$w + $bw}]
    }
    set p [create_debug_port u_ila_0 probe]
    set_property port_width $w $p
    set rc [catch {connect_debug_port $p $nets} err]
    if {$rc} { puts "PROBE_CONNECT_FAIL $p :: $err"; return 0 }
    set names {}
    foreach n $nets { lappend names [get_property NAME $n] }
    puts "PROBE_ADDED $p width=$w nets=[join $names ,]"
    return 1
}

# 实测教训：`-hier -filter {NAME =~ *tx_tdata*}` 会匹配到 400 个网，
#   尝试全接时报 ERROR: [Vivado 12-700] '64' vacant channels insufficient to
#   connect '400' debug nets。宽总线必须用**精确网名**，而它在综合后可能不存在
#   （实测 get_nets tx_tdata 为空，tx_tvalid 存在）。所以这个探测点直接不接。
# probe0 是 create_debug_core 自带的默认端口（宽度 1），必须先占用；
# 只用 create_debug_port 新建 probe1..n 而把 probe0 空着，opt_design 会报
#   ERROR: [Chipscope 16-213] The debug port 'u_ila_0/probe0' has 1 unconnected
#   channels (bits). This will cause errors during implementation.
# ---- 探针网名兜底（2026-12-04 重写）------------------------------------------
# 顶层改成 prj14_endpoint 之后，原来顶层直连的 tx_tvalid/tx_tready/tx_tlast
# 变成了 endpoint 的端口，顶层网名是 aur_tx_*。按旧名 get_nets 返回空表，
# 而 connect_debug_port 拿到空表会直接报
#   ERROR: [Common 17-162] Invalid option value specified for '-nets'
# 让整个构建在综合之后才失败（白烧一次 20 分钟综合）。所以改成：
# 每个探测点给一组候选网名，取第一个非空的；全空就跳过该点，绝不传空表。
proc pick_nets {cands} {
    foreach c $cands {
        # 注意：不能写 get_nets -quiet {*}$c —— {*} 会把列表拆成多个位置参数，
        # get_nets 只接受一个 patterns 参数，实测报
        #   ERROR: [Common 17-165] Too many positional options when parsing 'aur_tx_tlast'
        # 直接传列表本身（Tcl 里 $c 作为单个实参）才是 get_nets 期望的写法。
        set n [get_nets -quiet $c]
        if {[llength $n]} { return $n }
    }
    return {}
}

set p0_nets [pick_nets [list {aur_tx_tvalid aur_tx_tready aur_tx_tlast} \
                             {channel_up hard_err soft_err}]]
set p1_nets [pick_nets [list {aur_rx_tdata}]]
set p2_nets [pick_nets [list {channel_up lane_up hard_err soft_err}]]

set p0 [get_debug_ports -quiet u_ila_0/probe0]
if {[llength $p0] && [llength $p0_nets]} {
    set_property port_width [llength $p0_nets] $p0
    set rc [catch {connect_debug_port $p0 $p0_nets} err]
    if {$rc} { puts "PROBE0_CONNECT_FAIL $err"; exit 1 }
    puts "PROBE_USED u_ila_0/probe0 width=[llength $p0_nets]"
} elseif {[llength $p0]} {
    # probe0 必须占用，空着 opt_design 会报 Chipscope 16-213
    puts "BUILD_FAILED probe0_no_nets"
    exit 1
}
if {[llength $p1_nets]} { add_probe $p1_nets } else { puts "PROBE_SKIPPED aur_rx_tdata" }
if {[llength $p2_nets]} { add_probe $p2_nets } else { puts "PROBE_SKIPPED status" }

# ILA 核自身的采样时钟：所有探针都在 clk_aur 域，必须显式接，
# 否则 opt_design 报
#   ERROR: [Chipscope 16-213] The debug port 'u_ila_0/clk' has 1 unconnected
#   channels (bits). This will cause errors during implementation.
set ilaclk [get_nets -quiet clk_aur]
if {[llength $ilaclk] == 0} {
    set ilaclk [lindex [get_nets -quiet -hier -filter {NAME =~ *clk_aur*}] 0]
}
if {[llength $ilaclk]} {
    connect_debug_port u_ila_0/clk $ilaclk
    puts "ILA_CLK=[get_property NAME $ilaclk]"
} else {
    puts "ILA_CLK_MISSING"
    exit 1
}

# 调试核需要一路自由运行时钟，否则 opt_design 报
#   ERROR: [Chipscope 16-213] The debug port 'dbg_hub/clk' has 1 unconnected
#   channels (bits). This will cause errors during implementation.
set dbgclk [get_nets -quiet clk_init]
if {[llength $dbgclk] == 0} {
    set dbgclk [lindex [get_nets -quiet -hier -filter {NAME =~ *clk_init*}] 0]
}
if {[llength $dbgclk]} {
    connect_debug_port dbg_hub/clk $dbgclk
    puts "DBG_HUB_CLK=[get_property NAME $dbgclk]"
} else {
    puts "DBG_HUB_CLK_MISSING"
}

if {[llength [get_debug_ports -quiet -of_objects [get_debug_cores u_ila_0]]] == 0} {
    puts "BUILD_FAILED no_probe_connected"
    exit 1
}
puts "DEBUG_CORE_CREATED"

# Keep receive probes on the same GMII clock as all observed registers.
create_debug_core u_ila_rx ila
set rx_ila [get_debug_cores u_ila_rx]
set_property C_DATA_DEPTH 1024 $rx_ila
set_property C_INPUT_PIPE_STAGES 1 $rx_ila
set rx_clk [get_nets -quiet clk_mac]
if {[llength $rx_clk] != 1} { error "Expected one GMII clock net for RX ILA" }
connect_debug_port u_ila_rx/clk $rx_clk
set rx_port [get_debug_ports u_ila_rx/probe0]
foreach {bus width} {rxcal_rise 5 rxcal_fall 5 rxcal_gmii 12} {
    set bus_nets {}
    for {set index 0} {$index < $width} {incr index} {
        set bit_name [format {%s[%d]} $bus $index]
        set net [get_nets -quiet -filter [format {NAME == "%s"} $bit_name]]
        if {[llength $net] != 1} { error "Missing RX ILA $bit_name: $net" }
        lappend bus_nets [lindex $net 0]
    }
    set_property port_width $width $rx_port
    connect_debug_port $rx_port $bus_nets
    if {$bus ne "rxcal_gmii"} { set rx_port [create_debug_port u_ila_rx probe] }
}

# ---------- 3) 实现 ----------
set rc [catch {opt_design -debug_log} err]
if {$rc} { puts "BUILD_FAILED opt: $err"; exit 1 }
puts "OPT_DONE"

set rc [catch {place_design} err]
if {$rc} { puts "BUILD_FAILED place: $err"; exit 1 }
puts "PLACE_DONE"

set rc [catch {route_design} err]
if {$rc} { puts "BUILD_FAILED route: $err"; exit 1 }
puts "ROUTE_DONE"

# ---------- 4) 时序判据（先查再写位流） ----------
# 口径（skill vivado-workflow-discipline §9 的实测反例）：
#   -delay_type min_max 取到的是 setup/hold 里最差的那条，会把 hold 当 setup 报。
#   所以 setup 用 -delay_type max、hold 用 -delay_type min；最终数字以
#   report_timing_summary 落盘的报告文件为准，这里的即时查询只作旁证。
set wns ""
set whs ""
set tp [get_timing_paths -delay_type max -max_paths 1]
if {[llength $tp]} { set wns [get_property SLACK $tp] }
set tq [get_timing_paths -delay_type min -max_paths 1]
if {[llength $tq]} { set whs [get_property SLACK $tq] }
puts "POST_DEBUG_WNS=$wns"
puts "POST_DEBUG_WHS=$whs"

report_timing_summary -delay_type min_max -max_paths 20 -file [file join $out prj14_r2_timing_summary.rpt]
report_clocks        -file [file join $out prj14_r2_clocks.rpt]
report_utilization   -file [file join $out prj14_r2_utilization.rpt]
report_drc           -file [file join $out prj14_r2_drc.rpt]
report_bus_skew -file [file join $out prj14_r2_bus_skew.rpt]
report_methodology -file [file join $out prj14_r2_methodology.rpt]
report_timing -from [get_ports {eth_rxd[*] eth_rx_ctl}] -delay_type min_max -max_paths 20 -file [file join $out prj14_r2_rx_io.rpt]
report_timing -to [get_ports {eth_txd[*] eth_tx_ctl}] -delay_type min_max -max_paths 20 -file [file join $out prj14_r2_tx_io.rpt]
set topology [open [file join $out prj14_r2_rx_topology.txt] w]
foreach cell [get_cells -hier -filter {NAME =~ *g_rx_lane* || NAME =~ *u_idelayctrl* || NAME =~ *u_oddr_txc* || NAME =~ *u_bufg_rxc}] {
    set ref [get_property REF_NAME $cell]
    set loc [get_property LOC $cell]
    if {$loc eq ""} { continue }
    puts $topology "[get_property NAME $cell] $ref $loc"
    foreach pin [get_pins -of_objects $cell -filter {DIRECTION == IN && (NAME =~ */CLK* || NAME =~ */REFCLK || NAME =~ */C || NAME =~ */CB)}] {
        puts $topology "  $pin [get_nets -quiet -of_objects $pin] [get_clocks -quiet -of_objects $pin]"
    }
}
close $topology
write_checkpoint -force [file join $out prj14_r2_route.dcp]
report_io            -file [file join $out prj14_r2_io.rpt]
check_timing -verbose -file [file join $out prj14_r2_check_timing.rpt]
report_cdc -details -file [file join $out prj14_r2_cdc.rpt]
report_clock_interaction -file [file join $out prj14_r2_clock_interaction.rpt]

# 未约束端点判据：把 check_timing 报告里所有 "with no input/output delay" 的
# 摘要行原样打出来。不要用 regexp -all 数字符串出现次数 —— 报告开头的目录里也有
# 同样的字样，数出来会多算（实测把 0 个输出端口报成 2）。
set fh [open [file join $out prj14_r2_check_timing.rpt] r]
set ct [read $fh]
close $fh
foreach line [split $ct "\n"] {
    if {[string match "*with no input delay*" $line] ||
        [string match "*with no output delay*" $line]} {
        puts "CHECK_TIMING_LINE: [string trim $line]"
    }
}

if {$wns eq "" || $whs eq ""} { puts "BUILD_FAILED timing_unreadable"; exit 1 }
if {$wns < 0 || $whs < 0} {
    puts "TIMING_FAILED wns=$wns whs=$whs (bitstream not written)"
    exit 1
}

# ---------- 5) 位流与探针 ----------
set bit [file join $out prj14_r2.bit]
set ltx [file join $out prj14_r2.ltx]
set rc [catch {write_bitstream -force -file $bit} err]
if {$rc} { puts "BUILD_FAILED bitstream: $err"; exit 1 }
set rc [catch {write_debug_probes -force -file $ltx} err]
if {$rc} { puts "BUILD_FAILED ltx: $err"; exit 1 }

# VIO is an IP instance. Its named ports and width are audited directly
# in the paired LTX, which includes IP-level debug cores.
puts "BIT_EXISTS=[file exists $bit] size=[file size $bit]"
puts "LTX_EXISTS=[file exists $ltx] size=[file size $ltx]"
puts "BIT_PATH=$bit"
puts "LTX_PATH=$ltx"
puts "BUILD_OK [clock format [clock seconds]]"
close_project
