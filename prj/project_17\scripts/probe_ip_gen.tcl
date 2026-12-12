# =============================================================================
# probe_ip_gen.tcl -- prj17 IP 预生成探针（不产出设计，只验证 2023.1 能否生成）
#   目的：在写顶层之前确认 3×Aurora + DDR4 MIG 的 XCI 能 import + generate_target，
#         并导出 .veo 端口清单供顶层照抄。
#   用法：run_tcl(script_path=..., background=True) 或 vivado -mode batch -source
# =============================================================================
set script_dir [file normalize [file dirname [info script]]]
set prj_root   [file normalize [file join $script_dir ..]]
set scratch    D:/fpga/as3/scratch
set part_name  xcku060-ffva1156-2-i

puts "PROBE_START [clock format [clock seconds] -format {%Y-%m-%dT%H:%M:%S}]"
puts "PROBE_ROOT $prj_root"
puts "PROBE_SCRATCH $scratch"

if {[regexp {[^\x00-\x7F]} "$prj_root $scratch"]} {
    error "PROBE_PATH_NON_ASCII"
}
puts "TCL_OK [info patchlevel]"

file mkdir $scratch
create_project prj17_probe [file join $scratch probe] -part $part_name -force
set_property XPM_LIBRARIES {XPM_CDC XPM_MEMORY XPM_FIFO} [current_project]

set ip_list {}
foreach n {aurora_64b66b_0 aurora_64b66b_1 aurora_64b66b_2 ddr4_0} {
    set xci [file join $prj_root ip $n $n.xci]
    if {![file exists $xci]} { error "PROBE_XCI_MISSING $xci" }
    puts "PROBE_IMPORT $xci"
    import_ip -files $xci
    lappend ip_list $n
}
puts "PROBE_IP_COUNT [llength [get_ips]]"

set rc [catch {generate_target all [get_ips]} err]
if {$rc} {
    puts "PROBE_GEN_FAILED $err"
    error "PROBE_GEN_FAILED"
}
puts "PROBE_GEN_OK"

foreach n $ip_list {
    set ip [get_ips $n]
    if {[llength $ip] == 0} { puts "PROBE_IP_MISSING $n"; continue }
    puts "PROBE_IP $n part=[get_property IPDEF $ip]"
    foreach p {CONFIG.C_LINE_RATE CONFIG.C_REF_CLK_FREQ CONFIG.C_INIT_CLK
               CONFIG.C_GT_LOC_0 CONFIG.C_GT_REFCLK_SEL CONFIG.C_NUM_OF_LANES
               CONFIG.C_AURORA_WIDTH CONFIG.C_GT_REFCLK_FREQ CONFIG.C_MEM_PART
               CONFIG.C_S_AXI_DATA_WIDTH CONFIG.C_S_AXI_ADDR_WIDTH CONFIG.C_SYS_CLK
               CONFIG.C_UI_CLK CONFIG.C_BASEADDR} {
        if {![catch {get_property $p $ip} v]} { puts "PROBE_CFG $n $p = $v" }
    }
}
update_compile_order -fileset sources_1

# 导出每个 IP 的例化模板（.veo）清单，便于顶层照抄端口
foreach n $ip_list {
    set veo [glob -nocomplain [file join $scratch probe prj17_probe.srcs sources_1 ip $n *.veo]]
    puts "PROBE_VEO $n $veo"
}
close_project
puts "PROBE_DONE"
