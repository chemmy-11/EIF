"""Replay the actual prj17 G2/UI mailbox result words through both production
firmware parsers and the unmodified PC1 Controller. Only the PC1 endpoint uses
a register stub. A mismatch or unconsumed PL transaction is fatal.
"""
import hashlib
import os
from pathlib import Path
import queue
import subprocess
import sys
from zipfile import ZipFile

root=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(root/"pc"))
from dual_uart import Controller
from s0c1 import Frame,decode

out=root/"out/pair"
out.mkdir(exist_ok=True)
pc1=Path(sys.argv[1])
assert hashlib.file_digest(pc1.open("rb"),"sha256").hexdigest()=="c0b135ef0cfaa3675197bc3f28ed70c7593381b79e65ccf793e199765ff1290c"
with ZipFile(pc1) as z:
    prefix="sources/prj/project_16/"
    for f in ["pc/s0c1.py","pc/dual_uart.py","pc/requirements.txt"]:
        assert z.read(prefix+f)==(root/f).read_bytes()
    (out/"a.c").write_bytes(z.read(prefix+"fw/s0c1.c"))
(out/"b.c").write_bytes((root/"fw/s0c1.c").read_bytes())
cc=Path("D:/Xilinx/Vivado/2023.1/tps/mingw/9.3.0/win64.o/nt/bin")
env=os.environ.copy()
env["PATH"]=str(cc)+os.pathsep+env["PATH"]
for board in "ab":
    code=(root/"sim/replay_pair.c").read_text().replace("../fw/s0c1.c",board+".c")
    if board=="a":code=code.replace("PRJ17_REPLAY","PRJ16_REPLAY")
    (out/(board+"_uart.c")).write_text(code)
    subprocess.run([cc/"gcc.exe","-O2","-Wall","-Wextra","-Werror","-std=c11","-D__USE_MINGW_ANSI_STDIO=1",
                   board+"_uart.c","-o",board+".exe"],cwd=out,env=env,check=True)
transactions=(root/"out/xsim_fast/actual_pl.txt").read_text().splitlines()
# The independent negative control is deliberately excluded from the valid
# sequence. Calling OPEN before SnF completion must return BUSY and stay closed.
early=transactions.pop(3).split()
assert int(early[0],16)==(2<<32)+2 and int(early[1],16)&0xffffffff==2
(out/"pl_commands.txt").write_text("\n".join(transactions)+"\n")

class Endpoint:
    def __init__(self,board):
        self.log=(out/(board+"_mmio.log")).open("wb")
        args=[out/(board+".exe")]
        if board=="b":args.append(out/"pl_commands.txt")
        self.child=subprocess.Popen(args,stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=self.log,env=env,cwd=out)
        self.rx=queue.Queue()
        self.last=None
    def read(self,n):
        try:return self.rx.get(timeout=0.01)
        except queue.Empty:return b""
    def write(self,wire):
        self.last=decode(wire)
        self.child.stdin.write(wire)
        self.child.stdin.flush()
        while True:
            byte=self.child.stdout.read(1)
            if not byte:raise OSError("PL trace mismatch, see *_mmio.log")
            if byte==b"\0":break
            if byte!=b"\r":self.rx.put(byte)
        return len(wire)
    def close(self):
        self.child.stdin.close()
        self.log.close()
        assert self.child.wait(timeout=5)==0

ports={"RELAY_FIRST":Endpoint("b"),"SOURCE_SECOND":Endpoint("a")}
log=out/"pair.jsonl"
log.write_bytes(b"")
with Controller(list(ports),log,ports.__getitem__,timeout=1) as c:
    assert c.connect("A")=="SOURCE_SECOND"
    assert c.connect("B")=="RELAY_FIRST"
    for n,xid,size,mode in [(58,4,70176,"SNF"),(29,3,35088,"E2E")]:
        run="PC1_"+str(n)
        arms=c.arm_pair(run,xid,n,size,mode)
        assert not arms["B"].active
        for scope,duration in [("META",2 if n==58 else 1),("DATA",2)]:
            opened=c.open_gate("B",run,duration,scope)
            retry=c.by_board["B"].request(ports["RELAY_FIRST"].last,1)
            assert opened.tick==retry.tick and opened.active and retry.active
            assert opened.received_ns<opened.applied_ns and retry.received_ns<retry.applied_ns
            assert not c.close_gate("B",run).active
            print("G2_DUPLICATE",n,scope,opened.tick,retry.tick)
        if n==58:
            held=c.get_status("B","OUT",run)
            drained=c.get_status("B","OUT",run)
            print("OUT under stall and after drain",held,drained)
            assert (held.free_slots,held.peak_slots,drained.free_slots)==(69,59,128)
        assert not c.reset_run("B",run).active
        c.reset_run("A",run)
        print("PAIR_ARM_PASS",run,n,size,mode)
print("S5_PAIR_PASS 2 native C endpoints, actual B PL responses, 4 duplicate OPEN, zero extra MMIO")
