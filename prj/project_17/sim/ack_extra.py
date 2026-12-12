"""Stress both reverse hops with every frozen ACK, GE1 padding and corrupt frames.
Run after run_fast.py. Uses the same compiled production design units.
"""
from pathlib import Path
from prepare import blob,ipv4,ethernet,hexfile,VECTORS,PACKAGE,CASE
import argparse,hashlib,json,os,struct,subprocess,zlib

p=argparse.ArgumentParser()
p.add_argument("--vectors-repo",type=Path,required=True)
p.add_argument("--vivado",type=Path,default=Path("D:/Xilinx/Vivado/2023.1"))
a=p.parse_args()
root=Path(__file__).resolve().parents[1]
out=root/"out/xsim_fast"
manifest=json.loads(blob(a.vectors_repo,VECTORS,f"{PACKAGE}/test_vectors/manifest.json"))["cases"]
entries={e["path"].split("/")[-1]:e for c in manifest if c["case"]==CASE for e in c["packets"]}
packets=[]
for n,key in enumerate(["ACK_META.bin"]+[f"ACK_{i:04}.bin" for i in range(58)]):
    entry=entries[key]
    raw=blob(a.vectors_repo,VECTORS,f"{PACKAGE}/{entry['path']}")
    assert hashlib.sha256(raw).hexdigest()==entry["sha256"]
    assert int.from_bytes(raw[36:40],"big")==((n-1)&0xffffffff)
    packets.append(ipv4(raw,True,n))
valid=[ethernet(packet,True,i%4) for i,packet in enumerate(packets)]
bad_fcs=valid[0][:-1]+bytes([valid[0][-1]^1])
# Repair the outer FCS so the inner GPP2 CRC is the only failing check.
bad_crc=ethernet(packets[0][:-1]+bytes([packets[0][-1]^1]),True)
frames=[bad_fcs,bad_crc]+valid
hexfile(out/"reverse_ge.hex",b"".join(frames))
hexfile(out/"reverse_lengths.hex",map(len,frames))
hexfile(out/"reverse_ip.hex",b"".join(packets))
preamble=(out/"mig_stimulus.svh").read_text().split('  reg [7:0] opt')[0]
tb="""\x60timescale 1ps/1ps
module tb_ack;
  reg sys_rst=1,sys_clk_i=0;
  always #5000 sys_clk_i=~sys_clk_i;
  initial #180000 sys_rst=0;
  wire c0_init_calib_complete,c0_data_compare_error;
"""+preamble+r"""
  reg [7:0] ge [0:6999], ip [0:4719], lens [0:60];
  int pos=0,ca=0,cc=0;
  always @(posedge clk_c) if(c_tx_tvalid) begin
      if(c_tx_tkeep!==255 || c_tx_tlast!==((cc%80)==72) || cc>=4720) $fatal(1,"C length");
      for(int k=0;k<8;k++) begin
          if(c_tx_tdata[k*8+:8]!==ip[cc]) $fatal(1,"C byte %d",cc);
          cc++;
      end
  end
  always @(posedge clk_a) if(a_tx_tvalid) begin
      if(a_tx_tkeep!==255 || a_tx_tlast!==((ca%80)==72) || ca>=4720) $fatal(1,"A length");
      for(int k=0;k<8;k++) begin
          if(a_tx_tdata[k*8+:8]!==ip[ca]) $fatal(1,"A byte %d",ca);
          ca++;
      end
  end
  initial begin
      $readmemh("reverse_ge.hex",ge);
      $readmemh("reverse_ip.hex",ip);
      $readmemh("reverse_lengths.hex",lens);
      wait(host_ready);
      repeat(150) @(negedge clk_mac);
      for(int f=0;f<61;f++) begin
          for(int j=0;j<lens[f];j++) begin
              @(negedge clk_mac); gmii_dv=1; gmii_rx=ge[pos]; pos++;
          end
          @(negedge clk_mac); gmii_dv=0;
          repeat(12) @(negedge clk_mac);
      end
      repeat(400) @(negedge clk_mac);
      if(logic_path.bad_ack!==2 || logic_path.bad_return!==0 || ack_frames!==59 ||
         ack_c_frames!==59 || cc!=4720 || ca!=4720 || faults!==0 ||
         committed!==0 || accepted_c!==0 || starts!==0 || remaining!==0)
          $fatal(1,"ack test failed bad=%d ca=%d cc=%d flags=%b",logic_path.bad_ack,ca,cc,faults);
      $display("R3_ALL_ACK_PASS GE1=61 bad_FCS=1 bad_GPP2_CRC=1 padding=0..3 C_TX=59 B_RX=59 A_TX=59 bytes_per_hop=4720 G2=closed DDR=0");
      $finish;
  end
  initial begin #(180us); $fatal(1,"reverse timeout"); end
endmodule
"""
(out/"tb_ack.sv").write_text(tb)
bin=a.vivado/"bin"
def run(tool,*args):
    command=["cmd.exe","/d","/c","call",str(bin/(tool+".bat")),*args]
    with (out/("ack_"+tool+".log")).open("wb") as f:
        subprocess.run(command,stdout=f,stderr=subprocess.STDOUT,cwd=out,check=True)
run("xvlog","--sv","-i",".","-i","../sim_vectors","tb_ack.sv")
run("xelab","--mt","2","-L","unisims_ver","-L","unimacro_ver","-L","secureip","tb_ack","glbl","-s","tb_ack")
run("xsim","tb_ack","-runall","--log","ack_results.log")
report=(out/"ack_results.log").read_text(errors="replace")
print(report)
assert "R3_ALL_ACK_PASS" in report and "Fatal:" not in report

