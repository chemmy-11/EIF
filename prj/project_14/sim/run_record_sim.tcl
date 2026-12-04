# =============================================================================
# run_record_sim.tcl — 记录收发端到端单元仿真（xsim 工程流程）
# -----------------------------------------------------------------------------
# 用法：
#   vivado -mode batch -source D:/FPGA/prj/project_14/sim/run_record_sim.tcl \
#          -log <log> -journal <jou>
# 或在 MCP 侧：run_tcl(script_path=..., background=True) 轮询 job_id
#
# 产物（全部落 .tmp，工程目录零改动）：
#   .tmp/sim_record/sim_record.sim/sim_1/behav/xsim/simulate.log   仿真 transcript
#   .tmp/sim_record/sim_record.sim/sim_1/behav/xsim/xsim.dir/      快照
#
# 判据：transcript 里必须出现 TEST_PASS，且不得出现 TEST_FAIL / [FAIL]
# =============================================================================

set script_dir [file normalize [file dirname [info script]]]
set prj_root   [file normalize [file join $script_dir ..]]
set sim_root   [file join $prj_root .tmp sim_record]
set part_name  xcku060-ffva1156-2-i

if {[regexp {[^\x00-\x7F]} $sim_root]} {
    error "sim_root contains non-ASCII characters: $sim_root"
}

file delete -force $sim_root
file mkdir $sim_root

puts "SIM_ROOT=$sim_root"
puts "PRJ_ROOT=$prj_root"

create_project -force sim_record $sim_root -part $part_name

# ---- RTL（只加被测的三个文件，不拉整工程）----
set rtl_files [list \
    [file join $prj_root rtl crc32_stream.v] \
    [file join $prj_root rtl record_tx.v] \
    [file join $prj_root rtl record_rx.v]]
foreach f $rtl_files {
    if {![file exists $f]} { error "RTL missing: $f" }
}
add_files -fileset sources_1 $rtl_files
set_property include_dirs [list [file join $prj_root rtl]] [get_filesets sources_1]

# ---- Testbench ----
set tb [file join $prj_root sim tb_record_path.v]
if {![file exists $tb]} { error "TB missing: $tb" }
add_files -fileset sim_1 $tb
set_property include_dirs [list [file join $prj_root rtl]] [get_filesets sim_1]
set_property top tb_record_path [get_filesets sim_1]
set_property top_lib xil_defaultlib [get_filesets sim_1]

# ---- 跑到底（TB 自带 $finish 与看门狗）----
set_property -name {xsim.simulate.runtime} -value {all} -objects [get_filesets sim_1]
set_property -name {xsim.simulate.log_all_signals} -value {false} -objects [get_filesets sim_1]

launch_simulation -mode behavioral
puts "LAUNCH_DONE"

close_sim -quiet
puts "SIM_SCRIPT_DONE"
