"""Check final routed reports and expose all remaining warnings for review."""
from pathlib import Path
import argparse, hashlib, json, re
root=Path(__file__).resolve().parents[1]
out=root/"out"
r=out/"routed"
def read(name):
    return (r/(name+".rpt")).read_text(errors="replace")
def sha(path):
    with path.open("rb") as f:return hashlib.file_digest(f,"sha256").hexdigest()
if not __debug__:raise RuntimeError("Do not use -O")
timing=read("timing")
match=re.search(r"(?m)^\s*WNS\(ns\).*WPWS\(ns\).*\n[ \-]+\n([ \-0-9.]+)",timing)
assert match
nums=list(map(float,match[1].split()))
assert len(nums)==12
values={name:dict(slack_ns=nums[i],total_negative=nums[i+1],failing=int(nums[i+2]),endpoints=int(nums[i+3]))
        for i,name in [(0,"setup"),(4,"hold"),(8,"pulse")]}
clocks=read("clocks")
checks=dict((k,int(v)) for k,v in re.findall(r"checking (\w+) \((\d+)\)",timing))
route={k:int(v) for k,v in re.findall(r"# of ([\w ]+)\.+\s*:\s*(\d+)",read("route_status"))}
def rules(name):
    return {k:{"level":level.strip(),"count":int(n)} for k,level,n in
        re.findall(r"(?m)^\| +([A-Z0-9_-]+-\d+) +\| +([^|]+)\|[^|]+\| +(\d+) +\|",read(name))}
cdc=read("cdc").split("Source Clock:")[0]
crossings={k:{"level":s,"count":int(n)} for k,s,n in re.findall(r"(?m)^(CDC-\d+)\s+(\w+)\s+(\d+)",cdc)}
ports=read("board_bindings")
gt=re.findall(r"(?m)^GTHE3_CHANNEL GTHE3_CHANNEL_(X\d+Y\d+)\b",ports)
masks=re.findall(r"(?m)^c0_ddr4_dm_dbi_n\[(\d)\] INOUT (\S+) (\S+)",ports)
status=dict(timing=values,checks=checks,route=route,cdc=crossings,drc=rules("drc"),
            methodology=rules("methodology"),channels=gt,dm=masks)
print(json.dumps(status,indent=2))
assert "Vivado v.2023.1" in timing and "relay17_top" in timing
assert all(v["slack_ns"]>=0 and v["total_negative"]==v["failing"]==0 and v["endpoints"]>0 for v in values.values())
assert all(checks[k]==0 for k in ("no_clock","unconstrained_internal_endpoints","multiple_clock"))
assert route["nets with routing errors"]==0 and route["routable nets"]==route["fully routed nets"]>0
assert re.search(r"(?m)^eth_txc_fwd +8\.000 ",clocks)
assert crossings and "Critical" not in read("cdc")
for name in ["drc","methodology"]:
    assert not re.search(r"(?im)^\|[^|]*\| *(Critical|Error)",read(name))
    assert not re.search(r"(?im)^.*(?:Critical Warning|ERROR):",read(name))
assert sorted(gt)==["X1Y10","X1Y11","X1Y9"]
assert len(re.findall(r"(?m)^GTHE3_COMMON ",ports))==1
assert len(masks)==len(set(p for i,p,s in masks))==8 and all(s.startswith("POD12") for i,p,s in masks)
for i,p,s in masks:assert f"PACKAGE_PIN {p} [get_ports {{c0_ddr4_dm_dbi_n[{i}]}}]" in (root/"xdc/relay17_board.xdc").read_text()
assert re.search("uart_rxd IN AE33 LVCMOS18",ports) and re.search("uart_txd OUT AF34 LVCMOS18",ports)
for file in ["timing","pulse_width","clocks","drc","cdc","methodology","utilization","io","ip_status","check_timing","route_status","board_bindings","clock_interaction"]:
    assert len(read(file))>64
status["hashes"]={p.name:sha(p) for p in sorted(r.iterdir()) if p.is_file() and p.suffix in (".dcp",".bit",".ltx",".mmi",".xsa",".rpt")}
status["result"]="PASS"
(out/"hardware_audit.json").write_text(json.dumps(status,indent=2)+"\n")
print("R1_ROUTED_CHECKS_PASS review IP warning details and external assumptions separately")
