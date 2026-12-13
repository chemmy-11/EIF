#!/usr/bin/env python3
"""Compare the relay C-side captured beats against what board A actually sent.

Input file: one beat per line, as pasted from the peer's ILA dump:
    <index> <data_hex_16> <keep_hex_2> [LAST]
e.g.
    00 000052c7fc000045 ff
    31 0a7d0a2200000000 f0 LAST

The reference is rebuilt from PC1's own opt_tx ILA CSV using the AXI handshake
rule (tvalid && tready), which is what the source really put on the wire.

Note on the IP ID: the OS increments it per datagram, so bytes 4..5 differ
between two otherwise identical frames. `--ignore-ip-id` (default on) masks that
field so the comparison judges structure and payload, not packet bookkeeping.
"""
from __future__ import annotations

import argparse
import csv
import re
from pathlib import Path


def rebuild_reference(csv_path: Path) -> tuple[bytes, list[dict]]:
    rows = list(csv.reader(csv_path.open(newline="", encoding="utf-8", errors="replace")))
    idx = {h.strip(): i for i, h in enumerate(rows[0])}
    iv, ir = idx["a_tx_tvalid"], idx["a_tx_tready"]
    ik, idt, il = idx["a_tx_tkeep[7:0]"], idx["a_tx_tdata[63:0]"], idx["a_tx_tlast"]
    stream = bytearray()
    beats = []
    for row in rows[2:]:
        if len(row) <= max(iv, ir, ik, idt, il):
            continue
        if row[iv].strip() != "1" or row[ir].strip() != "1":
            continue
        keep, data, last = int(row[ik], 16), int(row[idt], 16), row[il].strip() == "1"
        for lane in range(8):
            if keep >> lane & 1:
                stream.append((data >> (lane * 8)) & 0xFF)
        beats.append({"keep": keep, "data": data, "last": last})
    return bytes(stream), beats


def parse_peer(path: Path) -> tuple[bytes, list[dict]]:
    beat_re = re.compile(r"^\s*(\d+)\s+([0-9a-fA-F]{16})\s+([0-9a-fA-F]{2})\s*(LAST)?\s*$")
    stream = bytearray()
    beats = []
    for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
        m = beat_re.match(line)
        if not m:
            continue
        data, keep = int(m.group(2), 16), int(m.group(3), 16)
        for lane in range(8):
            if keep >> lane & 1:
                stream.append((data >> (lane * 8)) & 0xFF)
        beats.append({"idx": int(m.group(1)), "keep": keep, "data": data,
                      "last": bool(m.group(4))})
    return bytes(stream), beats


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--peer-beats", type=Path, required=True)
    ap.add_argument("--pc1-csv", type=Path, required=True)
    ap.add_argument("--ignore-ip-id", dest="ignore_ip_id", action="store_true", default=True)
    ap.add_argument("--strict-ip-id", dest="ignore_ip_id", action="store_false")
    args = ap.parse_args()

    ref, ref_beats = rebuild_reference(args.pc1_csv)
    got, got_beats = parse_peer(args.peer_beats)

    print(f"reference (PC1 TX) : {len(ref)} B, {len(ref_beats)} beats")
    print(f"peer      (C  RX) : {len(got)} B, {len(got_beats)} beats")

    def ip_of(b):
        return int.from_bytes(b[2:4], "big") if len(b) >= 4 else None

    print(f"ip_total_length: ref={ip_of(ref)} peer={ip_of(got)}")
    if len(ref) >= 32 and len(got) >= 32:
        print(f"gpp2_magic: ref={ref[28:32]!r} peer={got[28:32]!r}")
        print(f"kind/dir/flags byte33..35: ref={ref[33:36].hex()} peer={got[33:36].hex()}")

    n = min(len(ref), len(got))
    # The IPv4 identification field changes per datagram (the OS increments it),
    # and the header checksum necessarily changes with it.
    MASK = {4, 5, 10, 11}
    diffs = []
    for i in range(n):
        if args.ignore_ip_id and i in MASK:
            continue
        if ref[i] != got[i]:
            diffs.append(i)

    same_len = len(ref) == len(got)
    only_ip_id = same_len and len(diffs) == 0 and not args.ignore_ip_id
    print(f"\nbyte_diffs = {len(diffs)} (over {n} common bytes)"
          f"{' [IP ID masked]' if args.ignore_ip_id else ''}")
    if diffs:
        if len(diffs) == 2 and set(diffs) == {4, 5}:
            print("  -> only bytes 4..5 differ: identical frame apart from the IP ID")
        else:
            for off in diffs[:24]:
                print(f"  off {off:4d} (beat {off // 8}, lane {off % 8}): "
                      f"pc1=0x{ref[off]:02X} peer=0x{got[off]:02X}")

    # Keep-pattern comparison matters because rx_ipv4 derives nbytes from it.
    kref = [b["keep"] for b in ref_beats]
    kgot = [b["keep"] for b in got_beats]
    print(f"\nkeep_sequence_match = {kref == kgot}")
    if kref != kgot:
        print(f"  ref keeps: {[f'{k:02x}' for k in kref]}")
        print(f"  peer keeps: {[f'{k:02x}' for k in kgot]}")

    verdict = ("IDENTICAL" if same_len and not diffs else
               "IDENTICAL_APART_FROM_IP_ID" if only_ip_id else "DIFFERS")
    print(f"\nVERDICT = {verdict}")
    if verdict.startswith("IDENTICAL"):
        print("=> relay C side received exactly what the source transmitted.")
        print("   A rejection at C is therefore NOT a byte/framing defect; it points at")
        print("   rx_ipv4 parser state (beat/good not reset per frame) or enable/link_up.")
    else:
        print("=> C side saw different bytes than the source sent.")
        print("   Look at g2.sv:62-63 (tail keep/shift) or outlet.sv:13 (rx_ipv4 params).")
    return 0 if verdict.startswith("IDENTICAL") else 1


if __name__ == "__main__":
    raise SystemExit(main())
