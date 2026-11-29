#!/usr/bin/env python3
"""Compare one classic pcap against one or both A3 transmitter logs."""

import argparse
import json
import socket
import struct
import sys
from pathlib import Path
from uuid import UUID

from a3_udp import SECOND, ReceiveCounts, compare, write_json


PCAP_FORMATS = {
    bytes.fromhex("d4c3b2a1"): ("<", 1000), bytes.fromhex("a1b2c3d4"): (">", 1000),
    bytes.fromhex("4d3cb2a1"): ("<", 1), bytes.fromhex("a1b23c4d"): (">", 1),
}


def packets(path):
    with path.open("rb") as capture:
        header = capture.read(24)
        if len(header) != 24 or header[:4] not in PCAP_FORMATS:
            raise ValueError("expected a classic pcap header")
        endian, scale = PCAP_FORMATS[header[:4]]
        linktype = struct.unpack_from(endian + "I", header, 20)[0] & 0xFFFF
        if linktype not in (0, 1):
            raise ValueError(f"unsupported pcap link type {linktype}")
        packet_header = struct.Struct(endian + "IIII")
        while raw := capture.read(16):
            if len(raw) != 16:
                raise ValueError("truncated pcap record header")
            seconds, fraction, length, _ = packet_header.unpack(raw)
            if length > 65535:
                raise ValueError("invalid pcap captured length")
            frame = capture.read(length)
            if len(frame) != length:
                raise ValueError("truncated pcap record data")
            yield linktype, seconds * SECOND + fraction * scale, frame


def udp_payload(linktype, frame):
    ip = 4 if linktype == 0 else 14
    if linktype == 1 and frame[12:14] != b"\x08\x00":
        return None
    if len(frame) < ip + 28 or frame[ip] >> 4 != 4 or frame[ip + 9] != 17:
        return None
    ipv4_words = frame[ip] & 15
    if ipv4_words < 5 or struct.unpack_from("!H", frame, ip + 6)[0] & 0x3FFF:
        return None
    udp = ip + 4 * ipv4_words
    if len(frame) < udp + 8:
        return None
    sport, dport, length = struct.unpack_from("!HHH", frame, udp)
    if length < 8 or length + udp > len(frame):
        return None
    return (frame[ip + 12:ip + 20], sport, dport), frame[udp + 8:udp + length]


def audit(args):
    tx_logs = [json.loads(path.read_text(encoding="utf-8")) for path in args.tx]
    streams = {}
    for tx in tx_logs:
        source, sport = tx["local"]
        destination, dport = tx["peer"]
        key = (socket.inet_aton(source) + socket.inet_aton(destination), sport, dport)
        if key in streams:
            raise ValueError("use one TX log per direction per audit")
        streams[key] = ReceiveCounts(UUID(tx["run_id"]), tx["direction"], tx["size"]), tx
    for linktype, stamp, frame in packets(args.pcap):
        udp = udp_payload(linktype, frame)
        if udp and udp[0] in streams:
            streams[udp[0]][0].record(udp[1], stamp)

    args.output.mkdir(parents=True, exist_ok=False)
    rows = []
    spans = []
    for counts, tx in streams.values():
        record = {**counts.result(), "kind": "pcap", "capture": str(args.pcap)}
        write_json(args.output / (counts.direction + ".json"), record)
        rows.append(compare(tx, record, args.tolerance))
        if counts.first_ns is not None:
            spans.append((counts.first_ns, counts.last_ns))
    overlap = None
    if len(spans) == 2:
        overlap = max(0, min(end for _, end in spans) - max(start for start, _ in spans)) / SECOND
    report = {"rows": rows, "observed_overlap_seconds": overlap}
    write_json(args.output / "audit.json", report)
    print(json.dumps(report, indent=2))
    return int(any(row["status"] != "MATCH" for row in rows))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pcap", required=True, type=Path)
    parser.add_argument("--tx", required=True, nargs="+", type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--tolerance", default=5, type=float)
    args = parser.parse_args()
    if len(args.tx) > 2 or not 0 < args.tolerance <= 20:
        parser.error("supply one or two TX results and a tolerance within (0, 20] percent")
    try:
        return audit(args)
    except (OSError, ValueError, KeyError) as exc:
        print(f"ERROR {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
