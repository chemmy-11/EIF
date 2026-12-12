"""Build the standalone ELF for the prj17 64 KiB LMB MicroBlaze."""
import argparse
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--vitis", type=Path, default=Path("D:/Xilinx/Vitis/2023.1"))
parser.add_argument("--output", type=Path, default=root / "out" / "firmware")
args = parser.parse_args()
args.output.mkdir(parents=True, exist_ok=True)
tool = args.vitis / "gnu/microblaze/nt/bin/mb-gcc.exe"
elf = args.output / "prj17_s0c1.elf"
flags = ["-mcpu=v11.0", "-mlittle-endian", "-mxl-soft-mul", "-mxl-soft-div", "-G0", "-Os",
         "-ffreestanding", "-fno-builtin", "-ffunction-sections", "-fdata-sections",
         "-Wall", "-Wextra", "-Werror", "-nostartfiles", "-nostdlib"]
subprocess.run([str(tool), "--version"], check=True)
subprocess.run([str(tool), *flags, str(root / "fw/start.S"), str(root / "fw/s0c1.c"),
                "-T", str(root / "fw/link.ld"), "-Wl,--gc-sections",
                f"-Wl,-Map,{args.output / 'prj17_s0c1.map'}", "-o", str(elf), "-lgcc"], check=True)
subprocess.run([str(tool.with_name("mb-readelf.exe")), "-h", "-l", str(elf)], check=True)

