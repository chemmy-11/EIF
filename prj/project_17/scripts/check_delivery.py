"""Offline verifier for an EIF prj17 delivery. No Vivado or hardware connection."""
from pathlib import Path, PurePosixPath
import argparse, hashlib, json, re, struct, tempfile, zipfile
import xml.etree.ElementTree as ET

def sha(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream,"sha256").hexdigest()

def audit(root):
    hw=root/"hw"
    fw=root/"fw"
    top=hw/"relay17_top"
    names=[".bit",".ltx",".xsa",".mmi"]
    bit,ltx,xsa,mmi=[top.with_suffix(n) for n in names]
    elf=fw/"prj17_s0c1.elf"
    build=json.loads((root/"BUILD.json").read_text(encoding="utf-8"))
    assert build["physical"]=="A" and build["role"]=="B/G2" and build["dna"]=="40020001012967C54470E105"
    assert build["interface_sha"]=="e8c38b4812712789a7d74bd81fc0cf5d81fd9513"
    with bit.open("rb") as f:
        data=f.read(500)
    assert b"relay17_top" in data and b"xcku060-ffva1156-2-i" in data
    with zipfile.ZipFile(xsa) as z:
        assert z.testzip() is None
        bits=[s for s in z.namelist() if s.endswith(".bit")]
        assert len(bits)==1 and z.read(bits[0])==bit.read_bytes(),bits
        hwh=[s for s in z.namelist() if s.endswith(".hwh")]
        text="\n".join(z.read(s).decode(errors="replace") for s in hwh).lower()
        for token in ["microblaze","axi_uartlite","0x40600000","0x44a00000","115200"]:
            assert token in text,token
    bsp=(root/"bsp/cpu/include/xparameters.h").read_text()
    for key,value in [("UART_BASEADDR","0x40600000"),("REGS_BASEADDR","0x44A00000"),("UART_BAUDRATE","115200"),("MICROBLAZE_ENDIANNESS","1")]:
        assert re.search(r"(?m)^#define XPAR_"+key+r"\s+"+value+r"U?\s*$",bsp),key
    tree=ET.parse(mmi)
    processors=[x for x in tree.findall(".//Processor") if x.get("InstPath","")=="control/relay_control_i/cpu"]
    assert len(processors)==1 and processors[0].get("Endianness","").lower()=="little"
    spaces=processors[0].findall(".//AddressSpace")
    assert any(int(x.get("Begin"),0)==0 and int(x.get("End"),0)==65535 for x in spaces)
    raw=elf.read_bytes()
    assert raw[:6]==b"\x7fELF\x01\x01"
    machine=struct.unpack_from("<H",raw,18)[0]
    entry,phoff=struct.unpack_from("<II",raw,24)
    size,num=struct.unpack_from("<HH",raw,42)
    assert machine==189 and entry==0 and num>0
    ends=[]
    for i in range(num):
        kind,offset,va,pa,nbytes,nmem=struct.unpack_from("<IIIIII",raw,phoff+i*size)
        if kind==1:
            assert va==pa and nbytes<=nmem and offset+nbytes<=len(raw)
            ends.append(va+nmem)
    assert ends and max(ends)<0xe000
    text=ltx.read_text(encoding="utf8")
    cores=json.loads(text)["ltx_root"]["ltx_data"][0]["debug_cores"]
    ilas=[c for c in cores if c["type"].startswith("ILA")]
    assert len(ilas)==5 and len({c["uuid"] for c in ilas})==5
    for c in ilas:
        assert set(p["portIndex"] for p in c["pins"])==set(range(5)),c["name"]
    for key in ["gate_ila","ddr_ila","l1_ila","l2_ila","ge_ila"]:
        assert key in text,key
    print("R5_BIT_XSA_BSP_ELF_PASS",dict(bit=sha(bit),ltx=sha(ltx),xsa=sha(xsa),
          elf=sha(elf),end=max(ends),processor=processors[0].get("InstPath")))
    checks=json.loads((root/"evidence/offline.json").read_text(encoding="utf8"))
    assert all(checks.get(k)=="PASS" for k in ("R1","R2","R3","R4","S5_pair"))
    assert checks["R6"]==checks["S6"]=="NOT_TESTED"
    assert (root/"pc/dual_uart.py").is_file() and (root/"pc/s0c1.py").is_file()
    assert build["driver"]==sha(root/"pc/dual_uart.py")
    hardware=json.loads((root/"evidence/hardware_audit.json").read_text(encoding="utf8"))
    for name,h in hardware["hashes"].items():
        if name.endswith(".dcp"):
            assert build["routed_dcp"]==h
        else:assert sha(hw/name)==h,name
    assert all((root/"pc"/n).read_bytes()==(root/"sources/prj/project_17/pc"/n).read_bytes()
               for n in ("dual_uart.py","s0c1.py","requirements.txt","ports.example.json"))
    assert (root/"wheels/pyserial-3.5-py2.py3-none-any.whl").is_file()
    print("R5_REPORTS_AND_DRIVER_PASS",build["source_sha"],build["synthesis_sha"],build["driver"])
    return build

def verify(path,digest,kind):
    got=sha(path)
    if digest and digest.lower()!=got:raise ValueError("archive hash mismatch")
    with zipfile.ZipFile(path) as z, tempfile.TemporaryDirectory(prefix="r17_") as tmp:
        assert z.testzip() is None
        root=Path(tmp)
        names=z.namelist()
        assert len(set(x.casefold() for x in names))==len(names)
        for name in names:
            f=PurePosixPath(name)
            if not name or f.is_absolute() or ".." in f.parts or "\\" in name or ":" in name:
                raise ValueError(name)
        z.extractall(root)
        lines=(root/"SHA256SUMS.txt").read_text(encoding="utf8").splitlines()
        entries=[line.split("  ",1) for line in lines]
        assert len(entries)==len(names)-1
        assert set(name for _,name in entries)==set(names)-{"SHA256SUMS.txt"}
        for want,name in entries:
            assert sha(root/name)==want,name
        if kind=="kit":audit(root)
        if kind=="evidence":
            build=json.loads((root/"BUILD.json").read_text())
            assert sha(root/"hw/relay17_top_routed.dcp")==build["routed_dcp"]
            for name,h in json.loads((root/"evidence/offline.json").read_text())["raw_sha256"].items():
                f=(root/("raw" if "/" in name else "evidence")/name)
                assert sha(f)==h,name
            for name,row in json.loads((root/"evidence/xci_check.json").read_text()).items():
                assert sha(root/f"xci/{name}/{name}.xci")==row["prj17_regenerated_sha256"]
            print("R5_DCP_XCI_RESULTS_PASS",build["routed_dcp"])
        print("ZIP_PASS",kind,"payload_files",len(entries),"bytes",path.stat().st_size,"sha256",got)

if __name__=="__main__":
    if not __debug__:raise RuntimeError("Do not run checks with python -O")
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("zip",type=Path)
    p.add_argument("--sha256",required=True)
    p.add_argument("--type",choices=["kit","evidence"],default="kit")
    a=p.parse_args()
    verify(a.zip,a.sha256,a.type)
