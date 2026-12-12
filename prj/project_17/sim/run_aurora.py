"""Replay both S0 link directions on four GT endpoints, using the actual
simulation products and prj15 shared-clock support files in the build."""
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
out = root / "out/xsim_gt"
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



generated=root/"out/vivado/prj17.gen/sources_1/ip"
sources=[]
for i in range(3):
    name=f"aurora_64b66b_{i}"
    path=generated/name
    for sub in ("ip_0/sim","ip_1/sim",name+"/src"):
        for file in sorted((path/sub).glob("*.v")):
            # The IP-local simulation copies of the GT primitive model are common.
            duplicate=next((x for x in sources if x.name==file.name),None)
            if duplicate:
                assert duplicate.read_bytes()==file.read_bytes()
            else:sources.append(file)
    example=path/name/"example_design"
    sources.append(example/(name+"_axi_to_drp.v"))
    sources.extend(example/"gt"/(name+"_"+f+".v") for f in ("multi_wrapper","ultrascale_rx_userclk","wrapper"))
    sources.extend([path/(name+"_core.v"),path/(name+".v")])
support=(baseline/"rtl/aurora_shared")
sources.extend(f for f in sorted(support.glob("*.v")) if f.name!="aurora_64b66b_0_support.v")
checks=[root/"sim/tb_aurora.sv",vivado/"data/verilog/src/glbl.v"]
lines=[f'verilog xil_defaultlib "{f.as_posix()}"' for f in sources]
lines.append(f'sv xil_defaultlib -i "{fixture.as_posix()}" "{checks[0].as_posix()}"')
lines.append(f'verilog xil_defaultlib "{checks[1].as_posix()}"')
(out/"vlog.prj").write_text("\n".join(lines+["nosort",""]),encoding="ascii")
run("xvlog","--relax","-L","uvm","-prj","vlog.prj","-log","xvlog.log")
libraries="xil_defaultlib gtwizard_ultrascale_v1_7_16 fifo_generator_v13_2_8 uvm unisims_ver unimacro_ver secureip xpm"
options=[s for lib in libraries.split() for s in ("-L",lib)]
run("xelab","--debug","typical","--relax","--mt","2",*options,"--snapshot","optics",
    "xil_defaultlib.tb_aurora","xil_defaultlib.glbl","--timescale","1ns/1ps","-log","elaborate.log")
(out/"capture_gt.tcl").write_text("log_wave /tb_aurora/up /tb_aurora/finished /tb_aurora/reset /tb_aurora/qlock\nrun all\nquit\n")
run("xsim","optics","-t","capture_gt.tcl","--log","results.log","--wdb","prj17_gt.wdb")
report=(out/"results.log").read_text(errors="replace")
print(report)
if "PRJ17_AURORA_PASS" not in report or re.search("Fatal:|ERROR:",report):
    raise SystemExit(1)
