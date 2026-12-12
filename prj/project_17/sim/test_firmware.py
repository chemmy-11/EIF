"""Replay original S0C1 bytes through the production C parser with a PL register stub."""
from pathlib import Path
import os
import re
import subprocess
import sys

root=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(root/"pc"))
from s0c1 import Frame, decode

out=root/"out/firmware_replay"
out.mkdir(parents=True,exist_ok=True)
bin_path=Path("D:/Xilinx/Vivado/2023.1/tps/mingw/9.3.0/win64.o/nt/bin")
environment=os.environ.copy()
environment["PATH"]=os.pathsep.join((str(bin_path),environment["PATH"]))
program=out/"replay_firmware.exe"
subprocess.run([str(bin_path/"gcc.exe"),"-O2","-std=c11","-D__USE_MINGW_ANSI_STDIO=1","-Wall","-Wextra","-Werror",
                str(root/"sim/replay_firmware.c"),"-o",str(program)],env=environment,check=True)


def frame(cmd,verb,args="-",board="B",run="REPLAY"):
    return Frame(board,"G1" if board=="A" else "G2",run,cmd,verb,args).encode()


valid_open=frame(3,"OPEN","20,DATA")
requests=[frame(1,"PING",board="A"),
          frame(1,"PING"),frame(2,"ARM","4,58,70176,SNF"),valid_open,valid_open,
          frame(3,"OPEN","21,DATA"),frame(2,"CLOSE"),frame(4,"OPEN","0,DATA"),
          frame(4,"CLOSE").replace(b"CLOSE",b"QLOSE"),frame(5,"STATUS"),
          frame(6,"CLOSE"),frame(7,"RESET_RUN"),frame(8,"ARM","4,58,70176,SNF"),
          frame(9,"ARM","4,58,70176,E2E",run="REPLAY_NEW")]
wire=b"".join(requests)
(out/"requests.bin").write_bytes(wire)
result=subprocess.run([str(program)],input=wire,stdout=subprocess.PIPE,stderr=subprocess.PIPE,
                      env=environment,check=True)
replies=result.stdout.replace(b"\r\n",b"\n")
(out/"uart_replies.bin").write_bytes(replies)
(out/"pl_register_stub.log").write_bytes(result.stderr)
frames=[decode(line+b"\n") for line in replies.splitlines()]
expected=[("NACK","WRONG_BOARD"),("RESULT","S0C1"),
          ("RECEIVED","-"),("APPLIED","901,156250000,0"),
          ("RECEIVED","-"),("APPLIED","902,156250000,1"),
          ("RECEIVED","-"),("APPLIED","902,156250000,1"),
          ("NACK","CMD_CONFLICT"),("NACK","STALE"),("NACK","BAD_ARG"),
          ("RESULT","1,156250000,0,128,262144,0,1,1,8"),
          ("RECEIVED","-"),("APPLIED","904,156250000,0"),
          ("RECEIVED","-"),("APPLIED","905,156250000,0"),("NACK","STALE"),
          ("RECEIVED","-"),("APPLIED","906,156250000,0")]
assert [(item.verb,item.args) for item in frames]==expected,frames
assert result.stderr.count(b"PL_STUB op=2")==1,result.stderr
words = re.findall(rb"words=([0-9a-f]{32})",result.stderr)
assert len(words) == 6
(out/"commit_words.hex").write_bytes(b"\n".join(words)+b"\n")
print("PRJ17_FIRMWARE_REPLAY_PASS commands=14 replies=19 replayed_open=1 register_stub_calls_for_open=1")

if "--apply-rtl" in sys.argv:
    trace = out/"actual_g2.txt"
    ticks = [line.split() for line in trace.read_text(encoding="ascii").splitlines()]
    assert [int(op) for op,*_ in ticks] == [1,2,5,3,4,1]
    assert all(code=="0" and hz=="156250000" for op,code,tick,hz,active in ticks)
    result = subprocess.run([str(program),str(trace)],input=wire,stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE,env=environment,check=True)
    replies = result.stdout.replace(b"\r\n",b"\n")
    (out/"actual_g2_uart_replies.bin").write_bytes(replies)
    frames = [decode(line+b"\n") for line in replies.splitlines()]
    actual = [frame.args for frame in frames if frame.verb=="APPLIED"]
    expected = [",".join(row[2:]) for row in ticks if row[0]!="5"]
    expected.insert(2,expected[1])
    assert actual == expected and len(frames)==19,frames
    print("PRJ17_WIRE_REPLAY_PASS serial_bytes=14 unique_PL_applications=5 duplicate_replayed=1")
