# 双端回归：饱和段（MODE=1，100000 帧/方向，随机 TX ready 停顿）
set DUAL_MODE 1
set DUAL_FRAMES 100000
source [file join [file dirname [info script]] run_dual_common.tcl]
