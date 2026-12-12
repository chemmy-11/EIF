"""Run after run_fast.py, using the already compiled frame_slots and XPM library."""
from pathlib import Path
import argparse,subprocess
root=Path(__file__).resolve().parents[1]
out=root/"out/xsim_fast"
p=argparse.ArgumentParser()
p.add_argument("--vivado",type=Path,default=Path("D:/Xilinx/Vivado/2023.1"))
bin=p.parse_args().vivado/"bin"
def run(tool,*args):
    cmd=["cmd.exe","/d","/c","call",str(bin/(tool+".bat")),*args]
    with (out/("banks_"+tool+".log")).open("wb") as f:
        subprocess.run(cmd,stdout=f,stderr=subprocess.STDOUT,cwd=out,check=True)
run("xvlog","--sv",str(root/"sim/tb_banks.sv"))
run("xelab","--mt","2","-L","unisims_ver","-L","unimacro_ver","-L","secureip","tb_banks","glbl","-s","tb_banks")
run("xsim","tb_banks","-runall","--log","banks_results.log")
report=(out/"banks_results.log").read_text(errors="replace")
print(report)
if "PRJ17_BANKS_PASS" not in report or "Fatal:" in report or "ERROR:" in report:
    raise SystemExit(1)
