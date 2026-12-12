# =============================================================================
# build_sw.tcl -- Vitis 2023.1 firmware build (MicroBlaze standalone, S0C1)
# -----------------------------------------------------------------------------
# Usage:  D:\vavido\Vitis\2023.1\bin\xsct.bat <this file>
# Input:  out/prj17_mb_ctrl.xsa   (from export_xsa.tcl, same build as the bitstream)
# Output: fw/build/prj17_ctrl/Debug/prj17_ctrl.elf
# Markers: SW_START / SW_PLATFORM_OK / SW_APP_OK / SW_OK <elf> / SW_*_FAILED
# =============================================================================
set script_dir [file normalize [file dirname [info script]]]
set prj_root   [file normalize [file join $script_dir ..]]
set xsa        [file join $prj_root out prj17_mb_ctrl.xsa]
set ws         [file join $prj_root fw build]
set src_dir    [file join $prj_root fw src]

puts "SW_START [clock format [clock seconds] -format {%Y-%m-%dT%H:%M:%S}]"
if {![file exists $xsa]} {
    puts "SW_FAILED xsa missing: $xsa"
    exit 1
}
cd $ws
# 每次从零建工作区：删 .metadata 会让会话与磁盘不一致、app build 静默空转；
# 整目录重建最可靠（源码在 fw/src，不在这里）。
if {[file exists $ws]} { file delete -force $ws }
file mkdir $ws
cd $ws
setws $ws

# Idempotent: drop old platform/app AND the workspace metadata
# (只删两个目录不够：.metadata 还记着旧 app，app create 会报"name already exists")
foreach d {prj17_plat prj17_ctrl .metadata .analytics} {
    if {[file exists [file join $ws $d]]} {
        file delete -force [file join $ws $d]
    }
}

if {[catch {
    platform create -name prj17_plat -hw $xsa -proc microblaze_0 -os standalone -out $ws
    platform generate
} err]} {
    puts "SW_PLATFORM_FAILED $err"
    exit 1
}
puts "SW_PLATFORM_OK"

if {[catch {
    app create -name prj17_ctrl -platform prj17_plat -domain standalone_domain -template "Empty Application(C)"
} err]} {
    puts "SW_APP_CREATE_FAILED $err"
    exit 1
}
puts "SW_APP_OK"

# Firmware sources
set app_src [file join $ws prj17_ctrl src]
if {![file exists $app_src]} {
    puts "SW_FAILED app src dir missing: $app_src"
    exit 1
}
foreach f {main.c} {
    set src [file join $src_dir $f]
    if {![file exists $src]} {
        puts "SW_FAILED source missing: $src"
        exit 1
    }
    file copy -force $src [file join $app_src $f]
    puts "SW_SRC_OK $f"
}

if {[catch {app build -name prj17_ctrl} err]} {
    puts "SW_BUILD_FAILED $err"
    exit 1
}

# Vitis 2023.1 批量 app build 会"只生成 makefile 不编译"（静默空转）。
# 直接在该目录跑 make，并显式补上 microblaze 工具链。
set dbg [file join $ws prj17_ctrl Debug]
set elf [file join $dbg prj17_ctrl.elf]
if {![file exists $elf]} {
    set gnu_bin [file join D:/vavido/Vitis/2023.1/gnu microblaze nt bin]
    if {[file isdirectory $gnu_bin]} {
        set ::env(PATH) "$gnu_bin;$::env(PATH)"
        puts "SW_TOOLCHAIN $gnu_bin"
    }
    if {[file exists [file join $dbg makefile]]} {
        if {[catch {exec make -C $dbg all 2>@1} out]} {
            puts "SW_MAKE_FAILED $out"
        } else {
            puts "SW_MAKE_OK"
        }
    } else {
        puts "SW_MAKE_NO_MAKEFILE $dbg"
    }
}

set elf [file join $ws prj17_ctrl Debug prj17_ctrl.elf]
if {![file exists $elf]} {
    puts "SW_FAILED elf missing: $elf"
    exit 1
}
puts "SW_OK $elf"
exit 0
