# =============================================================================
# run_sim.tcl -- prj17 数据面定向仿真（R2/R3/R4 离线判据）
# -----------------------------------------------------------------------------
# 用法：vivado -mode batch -source run_sim.tcl
# 产出：out/sim/tb_relay17.log（含 PASS/FAIL 与 TB_RESULT）
# 说明：Win11 上 xvlog 子进程可能因 NoDefaultCurrentDirectoryInExePath 找不到
#       compile.bat（PITFALLS #73），先把它设为 0。
# =============================================================================
set script_dir [file normalize [file dirname [info script]]]
set prj_root   [file normalize [file join $script_dir ..]]
set sim_dir    [file join $prj_root out sim]
file mkdir $sim_dir

set ::env(NoDefaultCurrentDirectoryInExePath) 0
set ::env(PYTHONUTF8) 1

puts "SIM_START [clock format [clock seconds] -format {%Y-%m-%dT%H:%M:%S}]"

set files [list \
    [file join $prj_root rtl relay17_ddr_wr.v] \
    [file join $prj_root rtl relay17_ddr_rd.v] \
    [file join $prj_root rtl relay17_gate.v] \
    [file join $prj_root rtl relay17_slot_pool.v] \
    [file join $prj_root rtl common axis_word_pack.v] \
    [file join $prj_root rtl common axis_word_unpack_f.v] \
    [file join $prj_root rtl common relay3_mac.v] \
    [file join $prj_root rtl common relay3_rewrap.v] \
    [file join $prj_root rtl common relay3_rx_buf.v] \
    [file join $prj_root rtl common ipv4_packet_extract.v] \
    [file join $prj_root vendor verilog-ethernet rtl axis_gmii_rx.v] \
    [file join $prj_root vendor verilog-ethernet rtl axis_gmii_tx.v] \
    [file join $prj_root vendor verilog-ethernet rtl lfsr.v] \
    [file join $prj_root sim relay17_axi_ram.v] \
    [file join $prj_root sim relay17_sim_top.v] \
    [file join $prj_root sim tb_relay17.v]]

# XPM ? xpm_cdc.sv ?? glbl?GSR???????????? glbl ??????
set glbl [file join $::env(XILINX_VIVADO) data verilog src glbl.v]
if {![file exists $glbl]} { error "GLBL_MISSING $glbl" }
lappend files $glbl

foreach f $files {
    if {![file exists $f]} { error "SIM_FILE_MISSING $f" }
}

cd $sim_dir

if {[catch {exec xvlog -L unisims_ver {*}$files 2>@1} err]} {
    puts "SIM_COMPILE_FAILED $err"
    exit 1
}
puts "SIM_COMPILE_OK"

if {[catch {exec xelab -L xpm -L unisims_ver -debug typical tb_relay17 glbl -s tb_relay17_sim 2>@1} err]} {
    puts "SIM_ELAB_FAILED $err"
    exit 1
}
puts "SIM_ELAB_OK"

set rc [catch {exec xsim tb_relay17_sim -runall 2>@1} err]
if {$rc} {
    puts "SIM_RUN_FAILED $err"
}
puts "SIM_DONE"
exit 0
