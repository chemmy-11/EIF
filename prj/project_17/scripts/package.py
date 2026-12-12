"""Prepare one independently usable pickup and a separately verifiable raw evidence bundle."""
import argparse
from pathlib import Path
import hashlib
import json
import re
import subprocess
from zipfile import ZipFile, ZIP_DEFLATED
from check_delivery import verify,sha

root=Path(__file__).resolve().parents[1]
out=root/"out"
repo=root.parents[1]
def git(*args):
    return subprocess.check_output(["git","-C",str(repo),*args]).decode().strip()

p=argparse.ArgumentParser(description=__doc__)
p.add_argument("--build",required=True)
p.add_argument("--label",required=True)
p.add_argument("--release",type=Path,default=out/"release")
args=p.parse_args()
if not __debug__:raise RuntimeError("Cannot verify with assertions disabled")
assert args.label.replace("-","").replace("_","").isalnum()
assert not git("status","--porcelain","--","prj/project_17")
build=git("rev-parse",args.build)
head=git("rev-parse","HEAD")
assert not git("diff","--name-only",build,head,"--","prj/project_17/rtl","prj/project_17/ip",
               "prj/project_17/xdc","prj/project_17/fw","prj/project_15")
log=(out/"build.console.log").read_text(errors="replace")
assert f"PRJ17_SOURCE_SHA={build}" in log
assert "PRJ17_BANKS=0 1 2 3 4 5 6 7" in log
assert "Incremental synthesis run: yes" not in log
assert (out/"memory_map.rpt").stat().st_size>512
assert (out/"routed/relay17_top.xsa").is_file()
for fname in ("build.tcl","resume_route.tcl","report.tcl","create_control.tcl","generate_ip.tcl"):
    assert not git("diff","--name-only",build,head,"--",f"prj/project_17/scripts/{fname}")
release=args.release
release.mkdir(exist_ok=True,parents=True)
report=out/"ACCEPTANCE.md"
assert report.is_file()
source_dirs=["prj/project_17","prj/project_15/rtl/aurora_shared","prj/project_15/rtl/relay3_mac.v",
             "prj/project_15/rtl/relay3_rewrap.v","prj/project_15/vendor/verilog-ethernet","LICENSE","THIRD_PARTY.md"]
tracked=subprocess.check_output(["git","-C",str(repo),"ls-files","-z","--",*source_dirs]).decode().split("\0")
build_data={"physical":"A","role":"B/G2","dna":"40020001012967C54470E105",
    "part":"xcku060-ffva1156-2-i","vivado":"2023.1 build 3865809",
    "source_sha":head,"synthesis_sha":build,
    "master":"9dc12146ef37a2c59b617f899736691021096d2b","r2":"a07fc99274b2e7b1de1c094076f80f55a774bb29",
    "prj16_hw":"649d953fcd44f7889fc24ff25b0def9b3c056910",
    "prj16_zip":"c0b135ef0cfaa3675197bc3f28ed70c7593381b79e65ccf793e199765ff1290c",
    "interface":"S0-v2-rc1 / S0C1",
    "interface_sha":"e8c38b4812712789a7d74bd81fc0cf5d81fd9513",
    "vectors_sha":"110265b335030fcbd3c9574a1f551858b16c9f6d",
    "driver":sha(root/"pc/dual_uart.py"),"routed_dcp":sha(out/"routed/relay17_top_routed.dcp"),
    "fw":"ELF separate after configuration and MIG calibration. 64 KiB LMB, no BSP library linked."}
(out/"BUILD.json").write_text(json.dumps(build_data,indent=2)+"\n",encoding="utf8")

def build_zip(kind):
    path=release/(args.label+"_"+kind+".zip")
    files={}
    def add(name,f):
        assert f.is_file() and name not in files and name.isascii(),(name,f)
        files[name]=f
    def folder(name,directory,extensions=None):
        for f in sorted(directory.rglob("*")):
            if f.is_file() and (extensions is None or f.suffix in extensions):
                add(name+"/"+f.relative_to(directory).as_posix(),f)
    for name,f in [("ACCEPTANCE.md",report),("BUILD.json",out/"BUILD.json"),
                   ("README.md",root/"README.md"),("scripts/check_delivery.py",root/"scripts/check_delivery.py")]:
        add(name,f)
    for f in ["offline.json","frame_audit.json","xci_check.json","pair_check.console.log","fw_rtl.console.log","hardware_audit.json"]:
        add("evidence/"+f,out/f)
    if kind=="kit":
        for f in sorted((out/"routed").glob("*")):
            if f.is_file() and f.suffix in {".bit",".ltx",".xsa",".mmi",".rpt"}:add("hw/"+f.name,f)
        folder("fw",out/"firmware")
        folder("bsp",out/"bsp")
        folder("pc",root/"pc",{".py",".json",".txt"})
        folder("wheels",out/"wheels",{".whl"})
        for file in ["program_board.tcl","load_firmware.tcl"]:add("scripts/"+file,root/"scripts"/file)
        for name in tracked:
            if name:add("sources/"+name,repo/name)
        for file in sorted((out/"sim_vectors").glob("*")):
            if file.suffix in {".json",".hex",".md",".py"}:add("vectors/"+file.name,file)
    else:
        add("hw/relay17_top_routed.dcp",out/"routed/relay17_top_routed.dcp")
        # Diagnostic attempts have their own namespace. Never package an obsolete binary.
        folder("diagnostics/reject_incremental",out/"reject_incremental",{".log"})
        first=out/"fail_9e49aad"
        for name in ("endpoints.tsv","negative.rpt","build.console.log","routed/timing.rpt","routed/cdc.rpt","routed/board_bindings.rpt"):
            if (first/name).is_file():add("diagnostics/9e49aad/"+name,first/name)
        for f in sorted(out.glob("*")):
            if f.name in {"doc.txt","smoke.console.log","fast_audit.json","ci.console.log"}:continue
            if ".backup." in f.name:continue
            if f.name.startswith(("dm_first","first_","ack_fail","analyze_slack","gt_missing","pre_synth","preflight_","xvlog_order_")):
                add("diagnostics/earlier/"+f.name,f)
                continue
            if f.is_file() and f.suffix in {".log",".rpt",".json",".jsonl",".txt"} and f.name!="BUILD.json" and "evidence/"+f.name not in files:
                add("evidence/"+f.name,f)
        for f in ["sim_vectors","xsim_ddr","xsim_fast","xsim_gt","firmware_replay","pair"]:
            for item in sorted((out/f).glob("*")):
                if item.is_file() and item.suffix in {".log",".sv",".svh",".wdb",".tcl",".hex",".txt",".json",".jsonl",".bin",".prj",".md",".c"}:
                    add("raw/"+f+"/"+item.name,item)
        for f in sorted((out/"vivado/prj17.runs").glob("*/runme.log")):
            add("runs/"+f.parent.name+"/runme.log",f)
        for f in sorted((out/"vivado/prj17.runs/impl_1").glob("*.rpt")):
            add("runs/impl_1/"+f.name,f)
        for f in sorted((out/"vivado/prj17.srcs/sources_1/ip").glob("*/*.xci")):
            add("xci/"+f.parent.name+"/"+f.name,f)
        for f in sorted((out/"control_bd/relay_control").rglob("*.xci")):
            add("xci/bd/"+f.name,f)
        add("xci/relay_control.bd",out/"control_bd/relay_control/relay_control.bd")
        add("runs/top_synth.tcl",out/"vivado/prj17.runs/synth_1/relay17_top.tcl")
        add("runs/impl.tcl",out/"vivado/prj17.runs/impl_1/relay17_top.tcl")
        add("runs/prj17.xpr",out/"vivado/prj17.xpr")
    for name,f in files.items():
        if f.suffix.lower() in (".txt",".log",".json",".jsonl",".py",".tcl",".md",".xpr"):
            if re.search(rb"github_pat_[A-Za-z0-9_]{20,}|gh[pousr]_[A-Za-z0-9]{29,}|BEGIN [A-Z0-9 ]*PRIVATE KEY|Authorization:\s*Bearer\s+\S+|password=[A-Za-z0-9!#$%]+|XILINXD_LICENSE_FILE=[\w@:/\\]+",f.read_bytes(),flags=re.I):
                raise ValueError(f"review private data before packaging {name}")
    listing="".join(f"{sha(files[name])}  {name}\n" for name in sorted(files))
    with ZipFile(path,"x",ZIP_DEFLATED,compresslevel=5) as z:
        for name,f in sorted(files.items()):
            z.write(f,name)
        z.writestr("SHA256SUMS.txt",listing)
    (release/(path.stem+"_SHA256SUMS.txt")).write_bytes(listing.encode())
    got=sha(path)
    verify(path,got,kind)
    (release/(path.name+".sha256")).write_bytes(f"{got}  {path.name}\n".encode("ascii"))
for kind in ["kit","evidence"]:build_zip(kind)
