"""Collect passing subtests. R5 has a separate clean-archive test after packaging."""
from pathlib import Path
import argparse,hashlib,json,subprocess,re
from check_delivery import sha
out=Path(__file__).resolve().parents[1]/"out"
if not __debug__:raise RuntimeError("Do not use -O")
args=argparse.ArgumentParser()
args.add_argument("--simulation-only",action="store_true")
a=args.parse_args()
evidence={}
def check(name,*matches):
    s=(out/name).read_text(encoding="utf8",errors="replace")
    assert not re.search(r"(?im)^(Fatal:|ERROR:)",s),name
    for pat in matches:assert re.search(pat,s),(name,pat)
    evidence[name]=sha(out/name)
    return s
mig=check("xsim_ddr/results.log",
    r"R2_CALIBRATED .*pre_cal_axi=\s*0",r"R2_SHORT_HOLD ns=2400 occupancy=1 reads=0 starts=0",
    r"R2_CLOSED hold_us=120 META=1 DATA=58 occupancy=59 AW=59 B=59 AR=0 starts=0",
    r"R2_STALL_FIRST free=69 valid=1 ready=0 retired=0",r"R2_STALL_LAST free=69 valid=1 last=1 ready=0 retired=0",
    r"R2_OPEN frames=59 beats=8836 B=59 AR=59 RLAST=59 retired=59 free=128 outlet=59 peak=59 faults=00",
    "PRJ17_MIG_PASS")
fast=check("xsim_fast/fast_results.log",r"R3_GE1_PASS frames=\s*59 bytes=\s*71988 FCS=59 peak=59 errors=0",
    r"R4_E2E_PASS frames=30 first_data_committed=\s*2 GE1=\s*30 faults=00000000",
    "R3_C_ONLY_PASS ge1_delta=1 ddr_writes_delta=0",
    "R3_OVERFLOW_PASS injected=129 accepted=128 overflow=1","PRJ17_FAST_PASS")
check("xsim_fast/ack_results.log","R3_ALL_ACK_PASS GE1=61 bad_FCS=1 bad_GPP2_CRC=1 padding=0..3 C_TX=59 B_RX=59 A_TX=59 bytes_per_hop=4720 G2=closed DDR=0")
check("xsim_fast/banks_results.log","PRJ17_BANKS_PASS slots=128 banks=8 rounds=2 rejected=2 checked_words=65536 bytes=524288 released=256 free=128")
check("xsim_fast/queue_results.log","PRJ17_QUEUE_PASS capacity=128 head_tail_wrap=1 full_reject=1 B_error=1 R_error=1 clear=1")
check("xsim_fast/gate_results.log","PRJ17_GATE_PASS closed=1 no_data=1 tail_budget=1 close_under_stall=1 overrun=1")
check("xsim_fast/wire_gate_results.log","PRJ17_WIRE_GATE_PASS applications=6")
check("fw_rtl.console.log","PRJ17_FIRMWARE_REPLAY_PASS commands=14 replies=19","PRJ17_WIRE_REPLAY_PASS")
gt=check("xsim_gt/results.log","PRJ17_AURORA_PASS")
assert sorted(re.findall(r"R3_GT id=\s*(\d) frames=\s*8 beats=\s*43",gt))==list("0123")
for name in ("xsim_ddr/prj17_mig.wdb","xsim_gt/prj17_gt.wdb","xsim_fast/fast.wdb","xsim_fast/tb_wire_gate.wdb","xsim_fast/tb_gate.wdb"):
    assert (out/name).stat().st_size>1000
    evidence[name]=sha(out/name)
check("loaders.console.log","PRJ17_LOADERS_MOCK_PASS cases=8 actual_board_actions=0")
check("pc1_clean.log","PC1_ZIP_PASS","PC1_S5_SOURCE_PASS")
pair=check("pair_check.console.log","PAIR_ARM_PASS PC1_58 58 70176 SNF","PAIR_ARM_PASS PC1_29 29 35088 E2E","S5_PAIR_PASS")
ticks=re.findall(r"G2_DUPLICATE (29|58) (META|DATA) (\d+) (\d+)",pair)
assert len(ticks)==4 and all(x==y for n,mode,x,y in ticks)
assert json.loads(check("dual_uart_results.json"))["status"]=="PASS"
frames=json.loads(check("frame_audit.json"))
assert [f["data_fragments"] for f in frames]==[58,29,58]
assert frames[0]["ip_hashes"]==frames[2]["ip_hashes"] and all(f["status"]=="PASS" for f in frames)
xcis=json.loads(check("xci_check.json"))
for name in ["aurora_64b66b_0","aurora_64b66b_1","aurora_64b66b_2","ddr4_0"]:
    cfg=xcis[name]
    assert sha(out/f"vivado/prj17.srcs/sources_1/ip/{name}/{name}.xci")==cfg["prj17_regenerated_sha256"]
    if name.endswith("_0"):assert cfg["boundary_matches"] and not any(cfg["differences"].values())
print("PRJ17_SIMULATION_AUDIT_PASS",len(evidence))
if a.simulation_only:raise SystemExit(0)
hw=json.loads(check("hardware_audit.json"))
assert hw["result"]=="PASS"
for name,h in hw["hashes"].items():assert sha(out/"routed"/name)==h
result=dict(R1="PASS",R2="PASS",R3="PASS",R4="PASS",S5_pair="PASS",R6="NOT_TESTED",S6="NOT_TESTED",
    R5_record="See the external R5_S5_verify.txt generated after both ZIPs are closed",
    S0_formal="BLOCKED",A_S3_sender_no_data_ACK="BLOCKED",physical_traffic="NOT_TESTED",
    peaks={k:int(re.search(r"peak_ingress=(\d+)",s)[1]) for k,s in [("real",mig),("fast",fast)]},
    BWD_64KiB=frames[2]["sha256"],BWD_32KiB=frames[1]["sha256"],duplicate_ticks=ticks,raw_sha256=evidence)
(out/"offline.json").write_text(json.dumps(result,indent=2)+"\n",encoding="utf8")
print("PRJ17_OFFLINE_PREPACK_PASS")
