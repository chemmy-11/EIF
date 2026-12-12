"""Check an unmodified PC1 pickup against the local relay project and ready-made vectors."""
import argparse,hashlib,json,tempfile,zipfile,sys,struct
from pathlib import Path
import xml.etree.ElementTree as et

root=Path(__file__).resolve().parents[1]
def digest(f):return hashlib.sha256(f.read_bytes()).hexdigest()
if not __debug__:raise RuntimeError("Run without -O")
src=Path(sys.argv[1])
assert digest(src)=="c0b135ef0cfaa3675197bc3f28ed70c7593381b79e65ccf793e199765ff1290c"
with tempfile.TemporaryDirectory() as temp,zipfile.ZipFile(src) as z:
    d=Path(temp)
    assert z.testzip() is None
    z.extractall(d)
    items=[s.split("  ",1) for s in (d/"SHA256SUMS.txt").read_text().splitlines()]
    assert len(items)+1==len(z.namelist())
    assert set(s for _,s in items)==set(z.namelist())-{"SHA256SUMS.txt"}
    for s,n in items:assert digest(d/n)==s,n
    print("PC1_ZIP_PASS",digest(src),len(items))
    cfg=json.loads((d/"BUILD.json").read_text())
    assert cfg["interface_sha"]=="e8c38b4812712789a7d74bd81fc0cf5d81fd9513"
    assert cfg["frozen_vectors_sha"]=="110265b335030fcbd3c9574a1f551858b16c9f6d"
    assert cfg["role"]=="physical B / A / G1"
    assert b"xcku060-ffva1156-2-i" in (d/"hw/source_top.bit").read_bytes()[:400]
    assert "ltx_data" in json.loads((d/"hw/source_top.ltx").read_text())["ltx_root"]
    cpu=et.parse(d/"hw/source_top.mmi").findall(".//Processor[@InstPath='control/source_control_i/cpu']")
    assert len(cpu)==1 and cpu[0].get("Endianness")=="Little"
    with zipfile.ZipFile(d/"hw/source_top.xsa") as x:
        assert x.testzip() is None
        hwh=x.read("source_control.hwh").lower()
        for name in [b"axi_uartlite",b"microblaze",b"0x40600000",b"0x44a00000",b"115200"]:assert name in hwh,name
    xpar=(d/"bsp/cpu/include/xparameters.h").read_text().lower()
    for name in ["0x40600000","0x44a00000","115200"]:assert name in xpar
    elf=(d/"fw/prj16_s0c1.elf").read_bytes()
    assert elf[:6]==b"\x7fELF\x01\x01" and struct.unpack_from("<H",elf,18)[0]==189 and struct.unpack_from("<I",elf,24)[0]==0
    for name in ["hw/source_top.bit","hw/source_top.ltx","hw/source_top.xsa","fw/prj16_s0c1.elf"]:
        print(name,digest(d/name))
    assert "PRJ16_AURORA_PASS" in (d/"evidence/aurora_local_xsim/results.log").read_text(errors="replace")
    for name in ["ack_ipv4.hex","bwd_64k_manifest.json","check_s0_candidate.py","opt_direction_a.hex","opt_direction_b.hex","optical_expected.hex","optical_lengths.hex","s0_gold.json","s0_v2_candidate_20261211.md"]:
        src=d/"evidence/sim_vectors"/name
        assert src.read_bytes()==(root/"out/sim_vectors"/name).read_bytes(),name
        print("SHARED_VECTOR",name,digest(src))
    for name in ["s0c1.py","dual_uart.py","requirements.txt","ports.example.json"]:
        inp=d/"sources/prj/project_16/pc"/name
        assert inp.read_bytes()==(root/"pc"/name).read_bytes(),name
        print("DRIVER",name,digest(inp))
    w=d/"evidence/wheels/pyserial-3.5-py2.py3-none-any.whl"
    target=root/"out/wheels"/w.name
    target.parent.mkdir(exist_ok=True)
    if not target.exists():
        with target.open("xb") as f:f.write(w.read_bytes())
    assert w.read_bytes()==target.read_bytes()
    print("PINNED_WHEEL",w.name,digest(w))
    print("PC1_S5_SOURCE_PASS",cfg)
