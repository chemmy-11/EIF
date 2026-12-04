"""Extract A2 signed PC-to-board DATA and ACK Ethernet frames for the r1 bench."""
import argparse
import hashlib
import os
from pathlib import Path
import shutil
import struct
import subprocess

A2_COMMIT = "86b1aea4e85525ef54cdc0caeb393385b46e2d00"
CAPTURE_ROOT = "results/raw/20261128_a2_s514_r2"
SOURCES = {
    0: ("pc1", "020000000a01083c03a02696", bytes([10, 10, 0, 1, 10, 10, 0, 2])),
    1: ("pc2", "020000000b01a82bdd76dfa2", bytes([10, 10, 0, 2, 10, 10, 0, 1])),
}


def get_capture_bytes(repo, relpath):
    git = shutil.which("git")
    if git is None and os.name == "nt":
        git = Path(os.environ["ProgramFiles"]) / "Git/cmd/git.exe"
    if git is None:
        raise FileNotFoundError("Git executable is required to read the fixed A2 commit")
    return subprocess.check_output([git, "-C", str(repo), "show", f"{A2_COMMIT}:{relpath}"])


def select_frames(capture, eth, ip_pair):
    if capture[:4] != bytes.fromhex("d4c3b2a1") or int.from_bytes(capture[20:24], "little") != 1:
        raise ValueError("Expected A2 signed captures in little-endian Ethernet pcap format")
    chosen = {2: [], 3: []}
    seen = set()
    offset = 24
    record = 0
    while offset + 16 <= len(capture):
        _, _, captured, _ = struct.unpack_from("<4I", capture, offset)
        start = offset + 16
        end = start + captured
        if end > len(capture):
            raise ValueError("Truncated pcap record")
        frame = capture[start:end]
        offset = end
        record += 1
        if frame[:14] != bytes.fromhex(eth + "0800") or frame[26:34] != ip_pair:
            continue
        ihl = 4 * (frame[14] & 15)
        ip_len = int.from_bytes(frame[16:18], "big")
        udp = frame[14+ihl:14+ip_len]
        if len(frame) < 14+ip_len or len(udp) < 14 or udp[2:4] != bytes.fromhex("b799"):
            continue
        if udp[8:12] != b"GPP2" or udp[13] not in chosen:
            continue
        kind = udp[13]
        if len(chosen[kind]) < 2 and udp[8:] not in seen:
            seen.add(udp[8:])
            chosen[kind].append((record, frame[:14+ip_len]))
        if all(len(group) == 2 for group in chosen.values()):
            return sorted(chosen[2] + chosen[3])
    raise ValueError("Missing two DATA and two ACK records in source capture")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("repository", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    for tag, (side, macs, ip_pair) in SOURCES.items():
        relpath = f"{CAPTURE_ROOT}/{side}/c2r2_{side}.pcap"
        capture = get_capture_bytes(args.repository, relpath)
        print(f"capture {side} commit={A2_COMMIT} sha256={hashlib.sha256(capture).hexdigest()}")
        frames = select_frames(capture, macs, ip_pair)
        with (args.output / f"gpp2_{tag}.mem").open("w", encoding="ascii") as out:
            for i, (record, frame) in enumerate(frames):
                print(f"  pcap_record={record} eth_bytes={len(frame)} sha256={hashlib.sha256(frame).hexdigest()}")
                out.write(f"@{i*1536:04x}\n")
                out.write(f"{len(frame) >> 8:02x} {len(frame) & 255:02x}\n")
                out.write(" ".join(f"{byte:02x}" for byte in frame) + "\n")


if __name__ == "__main__":
    main()
