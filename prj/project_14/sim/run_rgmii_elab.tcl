set prj_root [file normalize [file join [file dirname [info script]] ..]]
set work [file join $prj_root .tmp elab_rgmii_[pid]]
file mkdir $work
cd $work
set bin "D:/Xilinx/Vivado/2023.1/bin"
set uni "D:/Xilinx/Vivado/2023.1/data/verilog/src"

set prim [list BUFG IDELAYCTRL IDELAYE3 IDDRE1 ODDRE1]
set src {}
foreach p $prim { lappend src [file join $uni unisims $p.v] }
lappend src [file join $uni glbl.v]
lappend src [file join $prj_root rtl rgmii_if.v]
lappend src [file join $prj_root sim tb_rgmii_elab.v]

set rc [catch {exec [file join $bin xvlog.bat] -i $uni -i [file join $prj_root rtl] \
                    -log xvlog.log {*}$src 2>@1} out]
if {$rc} { puts "XVLOG_FAIL: $out"; exit 1 }
puts "XVLOG_OK"

set rc [catch {exec [file join $bin xelab.bat] tb_rgmii_elab glbl -s snap -log xelab.log \
                    --timescale 1ns/1ps 2>@1} out]
if {$rc} { puts "XELAB_FAIL: $out"; exit 1 }
puts "XELAB_OK"

exec [file join $bin xsim.bat] snap -R -log simulate.log 2>@1
set fh [open [file join $work simulate.log] r]; set txt [read $fh]; close $fh
foreach line [split $txt "\n"] {
    if {[regexp {ELAB_(STATE|PASS|FAIL)|ERROR:|Fatal:} $line]} { puts "> $line" }
}
if {![regexp {ELAB_PASS} $txt] || [regexp {ERROR:|Fatal:} $txt]} { error "RGMII_ELAB_FAILED $work" }
puts "RGMII_ELAB_PASS $work"
