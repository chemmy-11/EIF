# =============================================================================
# run_sim.tcl — prj15 定向仿真（独立轻量工程，不碰主工程）
# -----------------------------------------------------------------------------
# 只把数据面 RTL + vendor MAC + TB 放进一个临时工程跑 xsim，
# 不引入 Aurora/VIO IP（tb_relay3_core 只例化 relay3_core）。
# 用法： vivado -mode batch -source scripts/run_sim.tcl
# 标记： SIM_START / SIM_DONE / TB_RESULT 行见 xsim 输出
# =============================================================================
set script_dir [file normalize [file dirname [info script]]]
set prj_root   [file normalize [file join $script_dir ..]]
set sim_prj    [file join $prj_root vivado_sim]
set out_dir    [file join $prj_root out]
file mkdir $out_dir

puts "SIM_START [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%S]"
create_project sim_relay3 $sim_prj -part xcku060-ffva1156-2-i -force

set rtl_dir [file join $prj_root rtl]
set files [list \
    [file join $rtl_dir relay3_core.v] \
    [file join $rtl_dir relay3_mac.v] \
    [file join $rtl_dir relay3_beat_fifo.v] \
    [file join $rtl_dir relay3_rx_buf.v] \
    [file join $rtl_dir relay3_rewrap.v] \
    [file join $rtl_dir axis_word_unpack_f.v] \
    [file join $rtl_dir axis_word_pack.v] \
    [file join $rtl_dir async_fifo.v] \
    [file join $rtl_dir p2 ipv4_packet_extract.v] \
    [file join $prj_root vendor verilog-ethernet rtl axis_gmii_rx.v] \
    [file join $prj_root vendor verilog-ethernet rtl axis_gmii_tx.v] \
    [file join $prj_root vendor verilog-ethernet rtl lfsr.v] \
    [file join $prj_root sim tb_relay3_core.sv] ]
add_files -norecurse -fileset sources_1 $files
set_property file_type SystemVerilog [get_files [file join $prj_root sim tb_relay3_core.sv]]
set_property top tb_relay3_core [get_filesets sources_1]
set_property top tb_relay3_core [get_filesets sim_1]
set_property top_lib xil_defaultlib [get_filesets sim_1]

launch_simulation
run all
puts "SIM_DONE"
