"""Verify the production source RTL using the Vivado 2023.1 XSim engine."""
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
out = root / "out/xsim_fast"
out.mkdir(parents=True,exist_ok=True)
baseline = root.parent / "project_15"
bench = ("\x60timescale 1ps/1ps\n\x60define PRJ17_FAST_TEST\nmodule tb_fast;\n"
         "reg sys_rst=1, sys_clk_i=0;\n"
         "always #5000 sys_clk_i=~sys_clk_i;\n"
         "initial begin #180000 sys_rst=0; end\n"
         "wire c0_init_calib_complete, c0_data_compare_error;\n"
         '\x60include "mig_stimulus.svh"\nendmodule\n')
(out / "tb_fast.sv").write_text(bench, encoding="ascii")
stimulus = (root / "sim/mig_stimulus.svh").read_text(encoding="ascii")
(out / "mig_stimulus.svh").write_text(stimulus.replace("PRJ17_MIG_PASS", "PRJ17_FAST_PASS"), encoding="ascii")
binding = (fixture / "mig_binding.svh").read_text(encoding="ascii")
model = """reg calibrated_model=0, ui_clk_model=0;
always #1666 ui_clk_model=~ui_clk_model;
assign ui_clk=ui_clk_model;
assign ui_reset=reset_pb;
assign calibrated=calibrated_model;
initial begin #2000000 calibrated_model=1; end
aximodel model (.clk(ui_clk),.reset(ui_reset),.awaddr(awaddr),.awlen(awlen),
 .awready(awready),.awvalid(awvalid),.araddr(araddr),.arlen(arlen),.arvalid(arvalid),
 .wdata(wdata),.wlast(wlast),.wvalid(wvalid),.bready(bready),.rready(rready),
 .wready(wready),.bresp(bresp),.bvalid(bvalid),.arready(arready),.rdata(rdata),
 .rresp(rresp),.rlast(rlast),.rvalid(rvalid),.wr_fault(1'b0),.rd_fault(1'b0));
"""
binding, found = re.subn(r"\bddr4_0 u_ddr4\s*\(.*?\);",model,binding,flags=re.S)
if found != 1:
    raise RuntimeError("missing production MIG binding")
(out / "mig_binding.svh").write_text(binding,encoding="ascii")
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


def run_g2_with_wave(bench):
    run("xelab","--mt",2,"--debug","typical",bench,"-s",bench)
    signals = ("clk","start","command","done","result","tick","remaining","stage_full",
               "stage_done","tvalid","tready","tlast","starts","overrun")
    wave_tcl = out / f"{bench}_capture.tcl"
    paths = " ".join(f"/{bench}/gate/{signal}" for signal in signals)
    wave_tcl.write_text(f"log_wave {paths}\nrun all\nquit\n",encoding="ascii")
    run("xsim",bench,"-tclbatch",wave_tcl.name,"--wdb",f"{bench}.wdb")


rtl = [root / "rtl" / file for file in "relay_logic.sv ge_ack.sv frame_slots.sv ddr_frame_queue.sv g2.sv exchange.sv outlet.sv rx_ipv4.sv return_path.sv".split()]
mac = [baseline / file for file in ("rtl/relay3_mac.v", "rtl/relay3_rewrap.v",
       "vendor/verilog-ethernet/rtl/axis_gmii_rx.v", "vendor/verilog-ethernet/rtl/axis_gmii_tx.v",
       "vendor/verilog-ethernet/rtl/lfsr.v")]
xpm = [ip / f"xpm_{part}/hdl/xpm_{part}.sv" for part in ("cdc","memory","fifo")]
run("xvlog","--sv","-i",out,"-i",fixture,*xpm,*rtl,*mac,root/"sim/axi_model.sv",out/"tb_fast.sv",
    vivado/"data/verilog/src/glbl.v")
run("xelab","--debug","typical","--mt",2,"-L","unisims_ver","-L","unimacro_ver","-L","secureip","tb_fast","glbl","-s","tb_fast")
paths=" ".join("/tb_fast/"+name for name in "b_tx_tvalid b_tx_tlast b_tx_tready occupancy retired starts host_command host_done out_used accepted_c sent_mac faults".split())
(out/"capture_fast.tcl").write_text(f"log_wave {paths}\nrun all\nquit\n",encoding="ascii")
run("xsim","tb_fast","-tclbatch","capture_fast.tcl","--wdb","fast.wdb")
report = (out/"xsim.console.log").read_text(encoding="utf-8",errors="replace")
(out/"fast_results.log").write_text(report,encoding="utf-8")
print(report)
if "PRJ17_FAST_PASS" not in report or "Fatal:" in report:
    raise SystemExit(1)
for suite in ("queue","gate"):
    bench = f"tb_{suite}"
    run("xvlog","--sv",root/f"sim/{bench}.sv")
    if suite == "gate":
        run_g2_with_wave(bench)
    else:
        run("xelab","--mt",2,bench,"-s",bench)
        run("xsim",bench,"-runall")
    report = (out/"xsim.console.log").read_text(encoding="utf-8",errors="replace")
    (out/f"{suite}_results.log").write_text(report,encoding="utf-8")
    print(report)
    if f"PRJ17_{suite.upper()}_PASS" not in report or "Fatal:" in report:
        raise SystemExit(1)
if (root/"out/firmware_replay/commit_words.hex").exists():
    run("xvlog","--sv",root/"sim/tb_wire_gate.sv")
    run_g2_with_wave("tb_wire_gate")
    report = (out/"xsim.console.log").read_text(encoding="utf-8",errors="replace")
    (out/"wire_gate_results.log").write_text(report,encoding="utf-8")
    print(report)
    if "PRJ17_WIRE_GATE_PASS" not in report or "Fatal:" in report:
        raise SystemExit(1)
