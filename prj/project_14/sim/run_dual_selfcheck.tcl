# 双端回归：自检短例（MODE=0，300 帧/方向，无通道损伤）
set DUAL_MODE 0
set DUAL_FRAMES 300
source [file join [file dirname [info script]] run_dual_common.tcl]
