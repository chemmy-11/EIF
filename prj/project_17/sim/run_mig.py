"""Compile the actual project-generated MIG and the device model with standalone XSim.
Use the 2023.1 example export lists. The generated example and IP remain untouched.
"""
import shutil
import argparse
import os
from pathlib import Path
import re
import subprocess

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--vivado", type=Path, default=Path("D:/Xilinx/Vivado/2023.1"))
args = parser.parse_args()
vivado = args.vivado
bin_path = vivado / "bin/unwrapped/win64.o"
ip = vivado / "data/ip/xpm"
fixture = root / "out/sim_vectors"
out = root / "out/xsim_ddr"
out.mkdir(exist_ok=True)
baseline = root.parent / "project_15"
environment = os.environ.copy()
environment.update(XILINX_VIVADO=str(vivado), RDI_DATADIR=str(vivado / "data"),
                   RDI_APPROOT=str(vivado), RDI_BINROOT=str(vivado / "bin"),
                   RDI_LIBDIR=str(vivado / "lib/win64.o"), RDI_PLATFORM="win64",
                   TCL_LIBRARY=str(vivado / "tps/tcl/tcl8.5"),
                   PATH=os.pathsep.join(map(str,(vivado / "lib/win64.o",bin_path,vivado / "bin",
                                                environment["PATH"]))))
environment.pop("NoDefaultCurrentDirectoryInExePath",None)


def run(tool, *argv):
    executable = [str(bin_path / f"{tool}.exe")]
    if tool == "xsim":
        executable = ["cmd.exe","/d","/c","call",str(vivado / "bin/xsim.bat")]
    with (out / f"{tool}.console.log").open("wb") as log:
        subprocess.run([*executable, *map(str,argv)],
                       env=environment, cwd=out, stdout=log, stderr=subprocess.STDOUT, check=True)


rtl = [root / "rtl" / file for file in "relay_logic.sv ge_ack.sv frame_slots.sv ddr_frame_queue.sv g2.sv exchange.sv outlet.sv rx_ipv4.sv return_path.sv".split()]
mac = [baseline / file for file in ("rtl/relay3_mac.v", "rtl/relay3_rewrap.v",
       "vendor/verilog-ethernet/rtl/axis_gmii_rx.v", "vendor/verilog-ethernet/rtl/axis_gmii_tx.v",
       "vendor/verilog-ethernet/rtl/lfsr.v")]

example = root / "out/mig_example/ddr4_0_ex"
export = example / "ddr4_0_ex.ip_user_files/sim_scripts/ddr4_0/xsim"
imports = example / "imports"
for name in ["temp_mem.txt","temp_second_mem.txt"]:
    shutil.copy2(imports/name,out/name)
shutil.copy2(export/"glbl.v",out/"glbl.v")
common = " ".join('-i "' + path.as_posix() + '"' for path in (fixture,root/"sim",imports))
def sources(filename):
    return (export/filename).read_text().replace("../../../../",example.as_posix()+"/")
vlog = sources("vlog.prj").replace("xil_defaultlib --include","xil_defaultlib "+common+" --include")
add = ""
for lang, files in [("verilog",mac),("sv",[imports/f for f in
             ["arch_package.sv","proj_package.sv","ddr4_model.sv","interface.sv"]]+rtl+[fixture/"tb_mig.sv"])]:
    for f in files:
        add += f'{lang} xil_defaultlib {common} "{f.as_posix()}"\n'
assert 'verilog xil_defaultlib "glbl.v"' in vlog
vlog=vlog.replace('verilog xil_defaultlib "glbl.v"',add+'verilog xil_defaultlib "glbl.v"')
(out/"vlog.prj").write_text(vlog,encoding="ascii")
(out/"vhdl.prj").write_text(sources("vhdl.prj"),encoding="ascii")
run("xvlog","--relax","-L","uvm","-prj","vlog.prj","-log","xvlog.log")
run("xvhdl","--relax","-prj","vhdl.prj","-log","xvhdl.log")
opts=sources("elab.opt").split("--snapshot")[0].replace("--incr","").split()
run("xelab",*opts,"--snapshot","relay_mig","xil_defaultlib.tb_mig","xil_defaultlib.glbl","--timescale","1ns/1ps","-log","elaborate.log")
signals = "awvalid bvalid arvalid rvalid occupancy starts calibrated b_tx_tvalid b_tx_tlast b_tx_tready retired remaining host_done host_command accepted_c"
paths = " ".join("/tb_mig/"+sig for sig in signals.split())
(out/"capture_mig.tcl").write_text(f"log_wave {paths}\nrun all\nquit\n")
run("xsim","relay_mig","-t","capture_mig.tcl","--log","results.log","--wdb","prj17_mig.wdb")
report=(out/"results.log").read_text(errors="replace")
print(report)
if "PRJ17_MIG_PASS" not in report or re.search("Fatal:|ERROR:",report):
    raise SystemExit(1)
