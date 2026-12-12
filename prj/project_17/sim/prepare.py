"""Produce immutable-wire fixtures and a bench around the generated DDR model."""
import argparse
import hashlib
import ipaddress
import json
from pathlib import Path
import re
import struct
import subprocess
import zlib

INTERFACE = "e8c38b4812712789a7d74bd81fc0cf5d81fd9513"
VECTORS = "110265b335030fcbd3c9574a1f551858b16c9f6d"
PACKAGE = "results/raw/20261116_bgroup_final_implementation_v1/j0"
CASE = "BWD_64KiB"


def blob(repo, revision, name):
    return subprocess.check_output(["git", "-C", str(repo), "show", f"{revision}:{name}"])


def ipv4(payload, reply, ident):
    src, dst = ("10.10.0.2", "10.10.0.1") if reply else ("10.10.0.1", "10.10.0.2")
    datagram = struct.pack("!4H", 47001, 47001, 8+len(payload), 0) + payload
    header = struct.pack("!BBHHHBBH4s4s", 0x45, 0, 20+len(datagram), ident, 0, 64, 17, 0,
                         ipaddress.ip_address(src).packed, ipaddress.ip_address(dst).packed)
    value = sum(struct.unpack("!10H", header))
    while value > 0xffff:
        value = (value & 0xffff) + (value >> 16)
    return header[:10] + struct.pack("!H", value ^ 0xffff) + header[12:] + datagram


def ethernet(datagram, reply=False, padding=0):
    macs = bytes.fromhex("020000000b01a82bdd76dfa2" if reply else "a82bdd76dfa2020000000b01")
    frame = macs + b"\x08\x00" + datagram + bytes(padding)
    frame = frame.ljust(60, b"\0")
    return b"\x55"*7 + b"\xd5" + frame + struct.pack("<I", zlib.crc32(frame))


def hexfile(path, values):
    path.write_text("".join(f"{value:02x}\n" for value in values), encoding="ascii")


def prepare(root, repo):
    output = root / "out/sim_vectors"
    output.mkdir(parents=True, exist_ok=True)
    checker = output / "check_s0_candidate.py"
    checker.write_bytes(blob(repo, INTERFACE, "tests/fpga/s0/check_s0_candidate.py"))
    (output / "s0_v2_candidate_20261211.md").write_bytes(
        blob(repo, INTERFACE, "docs/freeze/s0_v2_candidate_20261211.md"))
    import sys
    with (output / "s0_gold.json").open("wb") as log:
        subprocess.run([sys.executable, str(checker), "--repo", str(repo)], stdout=log, check=True)
    optical = json.loads((output / "s0_gold.json").read_text())["optical_fixtures"]
    for direction, side in (("forward","a"),("reverse","b")):
        words = [
            f"{int(beat['tlast']):01x}{beat['tkeep']}{beat['tdata']}"
            for frame in optical if frame["direction"] == direction
            for beat in frame["beats"]
        ]
        assert len(words) < 128
        words.extend(["0"]*(128-len(words)))
        (output / f"opt_direction_{side}.hex").write_text("\n".join(words)+"\n",encoding="ascii")
    cases = json.loads(blob(repo, VECTORS, f"{PACKAGE}/test_vectors/manifest.json"))["cases"]
    case = next(item for item in cases if item["case"] == CASE)
    entries = {entry["path"].split("/")[-1]: entry for entry in case["packets"]}

    def frozen(name):
        entry = entries[name]
        value = blob(repo, VECTORS, f"{PACKAGE}/{entry['path']}")
        assert len(value) == entry["bytes"] and hashlib.sha256(value).hexdigest() == entry["sha256"]
        return value

    packets = [frozen("META.bin")] + [frozen(f"DATA_{i:04}.bin") for i in range(58)]
    payload = b"".join(packet[52:] for packet in packets[1:])
    assert len(payload) == 65536 and hashlib.sha256(payload).hexdigest() == case["payload_sha256"]
    ip_packets = [ipv4(packet, False, index) for index, packet in enumerate(packets)]
    gmii_packets = [ethernet(packet) for packet in ip_packets]
    half = next(item for item in cases if item["case"] == "BWD_32KiB")
    short=[]
    for i in range(30):
        name = "META.bin" if not i else f"DATA_{i-1:04}.bin"
        entry = next(item for item in half["packets"] if item["path"].endswith("/"+name))
        raw=blob(repo,VECTORS,f"{PACKAGE}/{entry['path']}")
        assert hashlib.sha256(raw).hexdigest()==entry["sha256"]
        short.append(ipv4(raw,False,i))
    assert hashlib.sha256(b"".join(d[80:] for d in short[1:])).hexdigest()==half["payload_sha256"]
    hexfile(output/"short_ip.hex",b"".join(short))
    hexfile(output/"short_lengths.hex",map(len,short))
    hexfile(output/"short_ge.hex",b"".join(ethernet(d) for d in short))
    ack = ipv4(frozen("ACK_META.bin"), True, 1)
    ack_gmii = ethernet(ack, reply=True)
    hexfile(output / "gmii_expected.hex", b"".join(gmii_packets))
    hexfile(output / "gmii_lengths.hex", map(len, gmii_packets))
    hexfile(output / "optical_expected.hex", b"".join(ip_packets))
    hexfile(output / "optical_lengths.hex", map(len, ip_packets))
    hexfile(output / "ack_ipv4.hex", ack)
    hexfile(output / "ack_gmii.hex", ack_gmii)
    (output / "bwd_64k_manifest.json").write_text(json.dumps(
        {"interface_sha": INTERFACE, "vector_sha": VECTORS, "case": CASE, "transfer_id": 4,
         "data_frames": 58, "ipv4_data_bytes": sum(map(len,ip_packets[1:])),
         "payload_sha256": case["payload_sha256"],
         "ipv4_sha256_by_frame": [hashlib.sha256(packet).hexdigest() for packet in ip_packets],
         "ack_ipv4_sha256": hashlib.sha256(ack).hexdigest()},
        indent=2) + "\n", encoding="ascii")


def bind_mig_example(root):
    example = root / "out/mig_example/ddr4_0_ex/imports/sim_tb_top.sv"
    original = example.read_text(encoding="ascii")
    bound = original.replace("module sim_tb_top;", "module tb_mig;")
    # Hold reset through glbl.GSR and several cycles of every application clock.
    bound, reset_changes = re.subn(r"sys_rst = 1'b0;\s*#200\s*sys_rst = 1'b1;\s*"
                                  r"en_model = 1'b0;\s*#5 en_model = 1'b1;\s*#200;",
                                  "sys_rst = 1'b1; en_model = 1'b0; #10ns en_model = 1'b1; #240ns;",
                                  bound, count=1)
    if reset_changes != 1:
        raise RuntimeError("unexpected generated MIG reset sequence")
    bound, changes = re.subn(r"\bexample_top\s+u_example_top\s*\(.*?\);",
                             '  \x60include "mig_stimulus.svh"', bound, flags=re.S)
    if changes != 1:
        raise RuntimeError("unexpected generated MIG example instance")
    (root / "out/sim_vectors/tb_mig.sv").write_text(bound, encoding="ascii")
    top = (root / "rtl/relay17_top.sv").read_text(encoding="ascii")
    start = top.index("    wire [31:0] awaddr;")
    end = top.index("    relay_ila gate_ila", start)
    binding = top[start:end]
    binding = binding.replace(".c0_sys_clk_i(clk_init)", ".c0_sys_clk_i(sys_clk_i)")
    binding = binding.replace(".reset(!sys_rst_n)", ".reset(reset_pb)")
    binding = binding.replace(".c0_ddr4_ck_t(c0_ddr4_ck_t)", ".c0_ddr4_ck_t(c0_ddr4_ck_t_int)")
    binding = binding.replace(".c0_ddr4_ck_c(c0_ddr4_ck_c)", ".c0_ddr4_ck_c(c0_ddr4_ck_c_int)")
    (root / "out/sim_vectors/mig_binding.svh").write_text(binding, encoding="ascii")
    directory = (root / "out/sim_vectors").as_posix()
    (root / "out/sim_vectors/fixture_path.svh").write_text(
        f'localparam string fixture_directory = "{directory}";\n', encoding="ascii")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vectors-repo", type=Path, required=True)
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    prepare(root,args.vectors_repo)
    bind_mig_example(root)
