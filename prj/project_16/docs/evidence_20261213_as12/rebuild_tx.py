#!/usr/bin/env python3
"""Rebuild the byte stream PC1 actually transmitted from a gate-ILA CSV dump.

The gate ILA on board A exposes the opt_tx AXI-Stream (a_tx_tdata / a_tx_tkeep /
a_tx_tlast / a_tx_tvalid). g1.sv emits non-final beats with keep=0xFF and packs
the final partial beat into the MS lanes (g1.sv:57-58), so a beat's bytes are
recovered lane by lane from the keep mask.

Usage:
  python rebuild_tx.py --csv <csv> --expect <META.bin> [--expect2 <DATA.bin>]
"""
from __future__ import annotations

import argparse
import csv
import hashlib
from pathlib import Path


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--csv", type=Path, required=True)
    ap.add_argument("--expect", type=Path, required=True)
    ap.add_argument("--out-text", type=Path)
    args = ap.parse_args()

    with args.csv.open(newline="", encoding="utf-8", errors="replace") as fh:
        rows = list(csv.reader(fh))
    header, _radix, body = rows[0], rows[1], rows[2:]

    def col(name):
        for i, h in enumerate(header):
            if h.strip() == name:
                return i
        raise SystemExit(f"column {name!r} not found in {header}")

    try:
        i_valid = col("a_tx_tvalid")
        i_keep = col("a_tx_tkeep[7:0]")
        i_data = col("a_tx_tdata[63:0]")
        i_last = col("a_tx_tlast")
        i_sample = col("Sample in Window")
    except SystemExit as exc:
        raise SystemExit(f"{exc}; available columns: {header}")

    beats = []
    for row in body:
        if len(row) <= max(i_valid, i_keep, i_data, i_last):
            continue
        if row[i_valid].strip() not in ("1", "1'b1"):
            continue
        keep = int(row[i_keep].strip(), 16)
        data = int(row[i_data].strip(), 16)
        beats.append({
            "sample": int(row[i_sample].strip()),
            "keep": keep,
            "data": data,
            "last": row[i_last].strip() in ("1", "1'b1"),
        })

    stream = bytearray()
    for index, beat in enumerate(beats):
        for lane in range(8):
            if beat["keep"] >> lane & 1:
                stream.append((beat["data"] >> (lane * 8)) & 0xFF)
        beat["byte_offset"] = len(stream)

    expected = args.expect.read_bytes()
    got = bytes(stream)

    print(f"beats_with_tvalid = {len(beats)}")
    if beats:
        print(f"first_beat_keep = 0x{beats[0]['keep']:02X}  last_beat_keep = 0x{beats[-1]['keep']:02X}"
              f"  last_beat_tlast = {beats[-1]['last']}")
    print(f"rebuilt_bytes = {len(got)}   expected_bytes = {len(expected)}")
    print(f"rebuilt_sha256 = {hashlib.sha256(got).hexdigest()}")
    print(f"expected_sha256 = {hashlib.sha256(expected).hexdigest()}")
    print(f"EXACT_MATCH = {got == expected}")

    if got != expected:
        limit = min(len(got), len(expected))
        diffs = [i for i in range(limit) if got[i] != expected[i]]
        print(f"first_diff_offset = {diffs[0] if diffs else 'none (length only)'}")
        print(f"diff_count_in_common_prefix = {len(diffs)}")
        for off in diffs[:16]:
            print(f"  off {off:4d} (beat {off // 8}, lane {off % 8}): "
                  f"got=0x{got[off]:02X} expected=0x{expected[off]:02X}")
        print("--- got head 64 ---")
        print(" ".join(f"{b:02x}" for b in got[:64]))
        print("--- expected head 64 ---")
        print(" ".join(f"{b:02x}" for b in expected[:64]))

    if args.out_text:
        args.out_text.write_text(
            f"beats={len(beats)} bytes={len(got)} match={got == expected}\n"
            f"sha256={hashlib.sha256(got).hexdigest()}\n"
            + "\n".join(f"beat {i:2d} off={b['byte_offset']:3d} keep=0x{b['keep']:02X} "
                        f"last={b['last']} data=0x{b['data']:016X}"
                        for i, b in enumerate(beats)) + "\n",
            encoding="utf-8")
    return 0 if got == expected else 1


if __name__ == "__main__":
    raise SystemExit(main())
