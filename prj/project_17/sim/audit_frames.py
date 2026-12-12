"""Independent post-run audit of raw valid-byte streams, Ethernet CRC and GPP2."""
from pathlib import Path
import hashlib
import json
import struct
import sys
import zlib

root=Path(__file__).resolve().parents[1]
vectors=root/"out/sim_vectors"
manifest=json.loads((vectors/"bwd_64k_manifest.json").read_text())
gold=json.loads((vectors/"s0_gold.json").read_text())

def read_lines(file):
    return [bytes.fromhex(line) for line in file.read_text().splitlines()]

def check(folder,half=False,mac=False):
    suffix="_32" if half else ""
    opt=read_lines(folder/("observed"+suffix+"_b.hex"))
    n=29 if half else 58
    assert len(opt)==n+1
    hashes=[hashlib.sha256(ip).hexdigest() for ip in opt]
    if not half:assert hashes==manifest["ipv4_sha256_by_frame"]
    data=b""
    eth=read_lines(folder/("observed"+suffix+"_mac.hex")) if mac else None
    if mac:assert len(eth)==n+1
    for idx,ip in enumerate(opt):
        assert len(ip)==int.from_bytes(ip[2:4],"big")
        assert ip[12:20]==bytes.fromhex("0a0a00010a0a0002")
        assert struct.unpack_from("!HHH",ip,20)==(47001,47001,len(ip)-20)
        gpp=ip[28:]
        assert gpp[:8]==b"GPP2\x01"+bytes([2 if idx else 1])+b"\x02\x00"
        transfer,seq,count,length,crc=struct.unpack_from("!5I",gpp,32)
        assert transfer==(3 if half else 4) and count==n and length==len(gpp)-52
        assert seq==((idx-1)&0xffffffff)
        assert zlib.crc32(gpp[:48]+gpp[52:])==crc
        if idx:data+=gpp[52:]
        if mac:
            frame=eth[idx]
            assert frame[:22]==b"\x55"*7+bytes.fromhex("d5a82bdd76dfa2020000000b010800")
            assert frame[22:-4]==ip
            assert zlib.crc32(frame[8:-4])==int.from_bytes(frame[-4:],"little")
    digest=hashlib.sha256(data).hexdigest()
    assert len(data)==(32768 if half else 65536)
    assert digest==("ff4292c7e7566525d108c28512afa28a82e1021fe14e7f61dae861fc76a2e718" if half else manifest["payload_sha256"])
    return dict(status="PASS",test=folder.name,transfer=transfer,frames=len(opt),data_fragments=n,
                gmii_fcs_verified=len(eth) if mac else 0,bytes=len(data),sha256=digest,ip_hashes=hashes)

fast=root/"out/xsim_fast"
rows=[check(fast,mac=True),check(fast,half=True,mac=True)]
if "--fast" not in sys.argv:
    real=root/"out/xsim_ddr"
    assert "PRJ17_MIG_PASS" in (real/"results.log").read_text(errors="replace")
    rows.append(check(real))
    assert rows[0]["ip_hashes"]==rows[-1]["ip_hashes"]
print(json.dumps(rows,indent=2))
