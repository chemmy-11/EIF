#!/usr/bin/env python3
"""Run A3 payload, pcap and Windows-portable loopback regressions."""

import argparse
import json
import struct
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path
from uuid import uuid4

from a3_udp import HEADER, MAGIC, ReceiveCounts, compare, data_body, encode_flags


def fixture_test(root):
    run_id = uuid4()
    direction, size, slots = "A2B", 100, 70_000
    counts = ReceiveCounts(run_id, direction, size)
    body = data_body(run_id, direction, size)

    def packet(seq, run=run_id):
        return HEADER.pack(MAGIC, run.bytes, 1, slots, seq, seq ^ 0xFFFFFFFF) + body

    frames = [packet(65536), packet(2), packet(2), packet(0, uuid4()), packet(3)[:-1] + bytes((body[-1] ^ 1,))]
    for stamp, payload in enumerate(frames):
        counts.record(payload, stamp)
    rx = {**counts.result(), "kind": "pcap"}
    sent = bytearray(slots)
    for seq in (0, 2, 3, 65536, slots - 1):
        sent[seq] = 1
    tx = {
        "kind": "tx", "run_id": str(run_id), "direction": direction, "size": size, "slots": slots,
        "flags": encode_flags(sent), "sent": 5, "window_seconds": 0.02, "target_mbps": 0.2,
        "per_second": [5], "skipped_slots": slots - 5, "send_errors": 0,
        "local": ["127.0.0.1", 47001], "peer": ["127.0.0.2", 47001],
    }
    expected = {"missing": 3, "matched": 2, "duplicates": 1, "reordered": 1, "corrupt": 1, "foreign": 1}
    observed = compare(tx, rx, 5)
    assert all(observed[key] == value for key, value in expected.items()), observed
    assert compare(tx, {**ReceiveCounts(run_id, direction, size).result(), "kind": "pcap"}, 5)["missing"] == 5
    assert compare({**tx, "target_mbps": 1}, rx, 5)["status"] == "INVALID_HOST"

    # Ethernet fixture, including malformed application data but structurally valid IPv4/UDP.
    eth = bytes(12) + b"\x08\x00"
    ports = struct.pack("!HH", 47001, 47001)
    ip_addresses = bytes((127, 0, 0, 1, 127, 0, 0, 2))
    with (root / "fixture.pcap").open("xb") as out:
        out.write(struct.pack("<IHHIIII", 0xA1B2C3D4, 2, 4, 0, 0, 2048, 1))
        for index, payload in enumerate(frames):
            ip = struct.pack("!BBHHHBBH", 0x45, 0, 28 + len(payload), 0, 0, 64, 17, 0) + ip_addresses
            frame = eth + ip + ports + struct.pack("!HH", 8 + len(payload), 0) + payload
            out.write(struct.pack("<IIII", 1, index * 100, len(frame), len(frame)))
            out.write(frame)
    (root / "fixture-tx.json").write_text(json.dumps(tx), encoding="utf-8")
    result = subprocess.run([sys.executable, "-B", str(Path(__file__).with_name("a3_pcap.py")),
                             "--pcap", str(root / "fixture.pcap"), "--tx", str(root / "fixture-tx.json"),
                             "--output", str(root / "fixture-audit")], capture_output=True, text=True, timeout=10)
    assert result.returncode == 1, (result.stdout, result.stderr)
    from_pcap = json.loads(result.stdout)["rows"][0]
    assert all(from_pcap[key] == value for key, value in expected.items()), from_pcap
    print(f"FIXTURE_OK {expected}", flush=True)


def loopback(root, mbps, seconds, duplex, port):
    run_ids = [str(uuid4()), str(uuid4())]
    start = datetime.fromtimestamp(time.time() + 4, tz=timezone.utc).isoformat()
    outputs = [root / "A", root / "B"]
    processes = []
    wait = str(seconds + 7)
    try:
        for index, side in enumerate(("A", "B")):
            command = [sys.executable, "-B", str(Path(__file__).with_name("a3_udp.py")), "run",
                       "--side", side, "--bind-ip", f"127.0.0.{index + 1}", "--peer-ip", f"127.0.0.{2 - index}",
                       "--port", str(port), "--size", "1200", "--output", str(outputs[index])]
            if index == 0 or duplex:
                command += ["--tx-id", run_ids[index], "--start-at", start, "--mbps", str(mbps), "--seconds", str(seconds)]
            if index == 1 or duplex:
                command += ["--rx-id", run_ids[1 - index], "--wait-seconds", wait]
            with (root / (side + ".log")).open("xb") as log:
                processes.append(subprocess.Popen(command, stdout=log, stderr=subprocess.STDOUT))
        for process in processes:
            assert process.wait(timeout=seconds + 15) == 0, "loopback process failed, see A.log and B.log"
    finally:
        for process in processes:
            if process.poll() is None:
                process.kill()
                process.wait()
    rows = []
    for index in range(2 if duplex else 1):
        tx = json.loads((outputs[index] / "tx.json").read_text(encoding="utf-8"))
        rx = json.loads((outputs[1 - index] / "rx.json").read_text(encoding="utf-8"))
        row = compare(tx, rx, 5)
        row.update(tx_cpu_seconds=tx["cpu_seconds"], rx_cpu_seconds=rx["cpu_seconds"], rx_wait_seconds=rx["window_seconds"])
        rows.append(row)
        print(json.dumps(row), flush=True)
    (root / "result.json").write_text(json.dumps(rows, indent=2), encoding="utf-8")
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--port", type=int, default=47001)
    parser.add_argument("--mbps", type=float, default=50)
    parser.add_argument("--seconds", type=float, default=15)
    parser.add_argument("--duplex", action="store_true")
    parser.add_argument("--diagnostic", action="store_true", help="record high-rate outcomes without asserting the target")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=False)
    fixture_test(args.output)
    rows = loopback(args.output, args.mbps, args.seconds, args.duplex, args.port)
    if not args.diagnostic and any(row["status"] != "MATCH" for row in rows):
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
