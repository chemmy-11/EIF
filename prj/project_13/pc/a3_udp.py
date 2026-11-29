#!/usr/bin/env python3
"""A3 UDP payload goodput and per-direction sequence reconciliation."""

import argparse
import base64
import csv
import hashlib
import json
import math
import multiprocessing as mp
import socket
import struct
import sys
import time
import zlib
from datetime import datetime
from pathlib import Path
from uuid import UUID


SECOND = 1_000_000_000
MAX_SLOTS = 12_000_000  # covers 500 Mb/s, 1200 B, 180 s
MAGIC = b"A3U1"
HEADER = struct.Struct("!4s16sB3xIII")
DIRECTION = {"A2B": 1, "B2A": 2}
CLOCK = time.perf_counter_ns


def encode_flags(flags):
    return base64.b64encode(zlib.compress(flags)).decode("ascii")


def decode_flags(record):
    total = record["slots"]
    if not 0 <= total <= MAX_SLOTS:
        raise ValueError("invalid slot count in result")
    decoder = zlib.decompressobj()
    packed = base64.b64decode(record["flags"], validate=True)
    flags = decoder.decompress(packed, total + 1)
    if not decoder.eof or decoder.unused_data or len(flags) != total:
        raise ValueError("invalid sequence flags in result")
    if flags.count(0) + flags.count(1) != total:
        raise ValueError("invalid sequence flag value")
    return flags


def data_body(run_id, direction, size):
    seed = run_id.bytes + bytes((DIRECTION[direction],))
    return hashlib.shake_256(seed).digest(size - HEADER.size)


class ReceiveCounts:
    def __init__(self, run_id, direction, size):
        self.run_id = run_id
        self.direction = direction
        self.code = DIRECTION[direction]
        self.size = size
        self.body = data_body(run_id, direction, size)
        self.flags = bytearray()
        self.unique = 0
        self.highest = -1
        self.duplicates = 0
        self.reordered = 0
        self.foreign = 0
        self.corrupt = 0
        self.first_ns = None
        self.last_ns = None
        self.per_second = {}

    def record(self, payload, stamp):
        if len(payload) < HEADER.size:
            self.corrupt += 1
            return
        magic, run, direction, total, seq, inverse = HEADER.unpack_from(payload)
        if magic != MAGIC or run != self.run_id.bytes or direction != self.code:
            self.foreign += 1
            return
        if (not 0 <= seq < total <= MAX_SLOTS or inverse != seq ^ 0xFFFFFFFF
                or len(payload) != self.size or payload[HEADER.size:] != self.body
                or (self.flags and total != len(self.flags))):
            self.corrupt += 1
            return
        if not self.flags:
            self.flags = bytearray(total)
        if self.flags[seq]:
            self.duplicates += 1
            return
        if seq < self.highest:
            self.reordered += 1
        self.highest = max(self.highest, seq)
        self.flags[seq] = 1
        self.unique += 1
        if self.first_ns is None:
            self.first_ns = stamp
        self.last_ns = stamp
        bucket = (stamp - self.first_ns) // SECOND
        self.per_second[bucket] = self.per_second.get(bucket, 0) + 1

    def result(self):
        return {
            "run_id": str(self.run_id), "direction": self.direction,
            "size": self.size, "slots": len(self.flags),
            "flags": encode_flags(self.flags), "unique": self.unique,
            "foreign": self.foreign, "corrupt": self.corrupt,
            "duplicates": self.duplicates, "reordered": self.reordered,
            "first_ns": self.first_ns, "last_ns": self.last_ns,
            "per_second": self.per_second,
        }


def write_json(path, data):
    with path.open("x", encoding="utf-8") as out:
        json.dump(data, out, indent=2)
        out.write("\n")


def receive(sock, args, ready):
    direction = "B2A" if args.side == "A" else "A2B"
    counts = ReceiveCounts(args.rx_id, direction, args.size)
    endpoint = (args.peer_ip, args.port)
    cpu_start = time.process_time()
    wall = time.time_ns()
    begin = CLOCK()
    end = begin + int(args.wait_seconds * SECOND)
    sock.settimeout(0.1)
    errors = 0
    print(f"RX_READY {sock.getsockname()} run={args.rx_id}", flush=True)
    ready.set()
    while CLOCK() < end:
        try:
            payload, source = sock.recvfrom(65535)
        except (socket.timeout, BlockingIOError):
            continue
        except ConnectionResetError:
            errors += 1
            continue
        if source != endpoint:
            counts.foreign += 1
            continue
        counts.record(payload, wall + CLOCK() - begin)
    elapsed = (CLOCK() - begin) / SECOND
    write_json(args.output / "rx.json", {
        **counts.result(), "kind": "rx", "peer": list(endpoint),
        "local": list(sock.getsockname()), "buffer_bytes": sock.getsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF),
        "window_start_ns": wall, "window_seconds": elapsed,
        "cpu_seconds": time.process_time() - cpu_start, "socket_errors": errors,
    })
    print(f"RX_DONE run={args.rx_id} unique={counts.unique} corrupt={counts.corrupt}", flush=True)


def wait_until(deadline, spin_ns):
    while True:
        remaining = deadline - CLOCK()
        if remaining <= 0:
            return
        if remaining > spin_ns:
            time.sleep((remaining - spin_ns) / SECOND)


def transmit(sock, args, slots, span, start):
    direction = "A2B" if args.side == "A" else "B2A"
    payload = bytearray(args.size)
    payload[HEADER.size:] = data_body(args.tx_id, direction, args.size)
    prefix = (MAGIC, args.tx_id.bytes, DIRECTION[direction], slots)
    endpoint = (args.peer_ip, args.port)
    sock.setblocking(False)
    flags = bytearray(slots)
    per_second = [0] * ((span + SECOND - 1) // SECOND)
    interval = span / slots
    spin = int(args.spin_us * 1000)
    end = start + span
    wall = time.time_ns() + start - CLOCK()
    cpu_start = time.process_time()
    seq = errors = attempted = 0
    first = last = None
    errors_sample = []
    sendto = sock.sendto
    next_earliest = start
    while seq < slots:
        wait_until(max(start + int(seq * interval), next_earliest), spin)
        now = CLOCK()
        if now >= end:
            break
        # Leave elapsed slots empty and avoid a catch-up burst after a deschedule.
        seq = max(seq, min(slots - 1, int((now - start) / interval)))
        HEADER.pack_into(payload, 0, *prefix, seq, seq ^ 0xFFFFFFFF)
        attempted += 1
        next_earliest = now + int(interval / 2)
        try:
            if sendto(payload, endpoint) != len(payload):
                raise OSError("short datagram send")
        except OSError as exc:
            errors += 1
            if len(errors_sample) < 5:
                errors_sample.append(f"slot {seq}: {exc}")
        else:
            flags[seq] = 1
            per_second[(now - start) // SECOND] += 1
            if first is None:
                first = wall + now - start
            last = wall + now - start
        seq += 1
    sent = sum(per_second)
    write_json(args.output / "tx.json", {
        "kind": "tx", "run_id": str(args.tx_id), "direction": direction,
        "local": list(sock.getsockname()), "peer": list(endpoint),
        "size": args.size, "slots": slots, "flags": encode_flags(flags),
        "sent": sent, "send_errors": errors, "error_samples": errors_sample,
        "skipped_slots": slots - attempted, "per_second": per_second,
        "target_mbps": args.mbps, "window_seconds": span / SECOND,
        "window_start_ns": wall, "first_ns": first, "last_ns": last,
        "spin_us": args.spin_us, "cpu_seconds": time.process_time() - cpu_start,
    })
    print(f"TX_DONE run={args.tx_id} sent={sent}/{slots} errors={errors} "
          f"payload_mbps={sent * args.size * 8000 / span:.3f}", flush=True)


def run(args):
    if not (args.tx_id or args.rx_id) or args.tx_id == args.rx_id:
        raise ValueError("choose at least one run ID; duplex requires two different IDs")
    if args.bind_ip == args.peer_ip:
        raise ValueError("bind and peer IPv4 addresses must differ")
    if args.bind_ip == "0.0.0.0" or args.peer_ip in ("0.0.0.0", "255.255.255.255"):
        raise ValueError("specify two unicast IPv4 addresses")
    if args.rx_id and not 0 < args.wait_seconds <= 3600:
        raise ValueError("receive wait must be within (0, 3600] seconds")
    if args.tx_id and args.rx_id and not args.start_at:
        raise ValueError("duplex requires a shared --start-at time")
    delay = 0
    if args.start_at:
        start_at = datetime.fromisoformat(args.start_at)
        if start_at.utcoffset() is None:
            raise ValueError("--start-at requires a timezone offset")
        delay = start_at.timestamp() - time.time()
        if not args.tx_id or not 2 < delay <= 900:
            raise ValueError("start must be 2 to 900 seconds in the future for a transmitter")
    start = CLOCK() + int(delay * SECOND)
    if args.tx_id:
        if not (0 < args.mbps <= 1000 and 0 < args.seconds <= 1800 and 0 < args.spin_us <= 2000):
            raise ValueError("invalid sender rate, duration or spin interval")
        pps = args.mbps * 1_000_000 / (8 * args.size)
        slots = args.count if args.count is not None else math.floor(pps * args.seconds)
        span = round(slots / pps * SECOND) if args.count is not None else round(args.seconds * SECOND)
        if not (1 <= slots <= MAX_SLOTS and 0 < span <= 1800 * SECOND):
            raise ValueError(f"duration/rate combination requires 1 to {MAX_SLOTS} slots and at most 1800 seconds")
        if args.rx_id and args.wait_seconds < delay + span / SECOND + 2:
            raise ValueError("duplex receive wait must cover transmit start, duration and at least 2 s drain")

    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        if hasattr(socket, "SO_EXCLUSIVEADDRUSE"):
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_EXCLUSIVEADDRUSE, 1)
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4 * 1024 * 1024)
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 1024 * 1024)
        sock.bind((args.bind_ip, args.port))
        args.output.mkdir(parents=True, exist_ok=False)
        if args.rx_id and not args.tx_id:
            receive(sock, args, mp.Event())
            return 0
        receiver = None
        try:
            if args.rx_id:
                ready = mp.Event()
                receiver = mp.Process(target=receive, args=(sock, args, ready), daemon=True)
                receiver.start()
                if not ready.wait(5) or (args.start_at and CLOCK() >= start):
                    raise ValueError("local receiver did not bind before transmit start")
            transmit(sock, args, slots, span, start if args.start_at else CLOCK())
            if receiver:
                receiver.join()
                if receiver.exitcode:
                    return 2
        finally:
            if receiver and receiver.is_alive():
                receiver.terminate()
                receiver.join()
    return 0


def compare(tx, rx, tolerance):
    if tx["kind"] != "tx" or rx["kind"] not in ("rx", "pcap"):
        raise ValueError("expected a TX result and an RX or capture result")
    for field in ("run_id", "direction", "size"):
        if tx[field] != rx[field]:
            raise ValueError(f"result mismatch: {field}")
    if rx["kind"] == "rx" and (tx["local"] != rx["peer"] or tx["peer"] != rx["local"]):
        raise ValueError("result mismatch: local/peer addresses")
    sent = decode_flags(tx)
    received = decode_flags(rx)
    if received and len(received) != len(sent):
        raise ValueError("result mismatch: scheduled slot count")
    sent_count, rx_count = sent.count(1), received.count(1)
    if sent_count != tx["sent"] or rx_count != rx["unique"]:
        raise ValueError("result counts disagree with sequence flags")
    matched = (int.from_bytes(sent, "little") & int.from_bytes(received, "little")).bit_count()
    missing = sent_count - matched
    unexpected = rx_count - matched
    size = tx["size"]
    seconds = tx["window_seconds"]
    tx_rate = sent_count * size * 8 / seconds / 1_000_000
    target = tx["target_mbps"]
    deviation = target * tolerance / 100
    full_seconds = tx["per_second"][:math.floor(seconds)]
    rate_ok = (abs(tx_rate - target) <= deviation
               and all(abs(n * size * 8 / 1_000_000 - target) <= deviation for n in full_seconds))
    if not rate_ok or tx["send_errors"] or rx.get("socket_errors") or not sent_count:
        status = "INVALID_HOST"
    elif missing or unexpected or rx["corrupt"] or rx["duplicates"] or rx["reordered"]:
        status = "DIFFERENCE"
    else:
        status = "MATCH"
    return {
        "run_id": tx["run_id"], "direction": tx["direction"], "observation": rx["kind"],
        "status": status, "size": size, "seconds": seconds,
        "target_mbps": target, "tolerance_pct": tolerance, "rate_ok": rate_ok,
        "tx_mbps": tx_rate, "matched_mbps": matched * size * 8 / seconds / 1_000_000,
        "matched_data_mbps": matched * (size - HEADER.size) * 8 / seconds / 1_000_000,
        "tx_pps": sent_count / seconds, "matched_pps": matched / seconds,
        "sent": sent_count, "skipped": tx["skipped_slots"], "send_errors": tx["send_errors"],
        "matched": matched, "missing": missing, "missing_pct": 100 * missing / sent_count if sent_count else None,
        "unexpected": unexpected, "foreign": rx["foreign"], "corrupt": rx["corrupt"],
        "duplicates": rx["duplicates"], "reordered": rx["reordered"],
    }


def judge(args):
    tx = json.loads(args.tx.read_text(encoding="utf-8"))
    rx = json.loads(args.rx.read_text(encoding="utf-8"))
    if not 0 < args.tolerance <= 20:
        raise ValueError("tolerance must be within (0, 20] percent")
    result = compare(tx, rx, args.tolerance)
    print(json.dumps(result, indent=2))
    if args.csv:
        with args.csv.open("x", newline="", encoding="utf-8") as out:
            writer = csv.DictWriter(out, fieldnames=list(result))
            writer.writeheader()
            writer.writerow(result)
    return int(result["status"] != "MATCH")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    transfer = commands.add_parser("run", help="send, receive or do both on one bound socket")
    transfer.add_argument("--side", choices=("A", "B"), required=True)
    transfer.add_argument("--bind-ip", required=True)
    transfer.add_argument("--peer-ip", required=True)
    transfer.add_argument("--port", type=int, choices=range(1, 65536), metavar="PORT", default=47001)
    transfer.add_argument("--size", type=int, choices=range(HEADER.size, 1473), metavar="BYTES", default=1200)
    transfer.add_argument("--tx-id", type=UUID)
    transfer.add_argument("--rx-id", type=UUID)
    transfer.add_argument("--seconds", type=float, default=15)
    transfer.add_argument("--count", type=int, help="use a fixed number of slots for smoke tests")
    transfer.add_argument("--mbps", type=float, default=2)
    transfer.add_argument("--wait-seconds", type=float, default=45)
    transfer.add_argument("--spin-us", type=float, default=300)
    transfer.add_argument("--start-at", help="ISO-8601 send start with timezone, optional")
    transfer.add_argument("--output", type=Path, required=True, help="new result directory")
    check = commands.add_parser("judge", help="compare TX acceptance to received sequence and contents")
    check.add_argument("--tx", type=Path, required=True)
    check.add_argument("--rx", type=Path, required=True)
    check.add_argument("--tolerance", type=float, default=5)
    check.add_argument("--csv", type=Path)
    args = parser.parse_args()
    try:
        if args.command == "run":
            # Reject DNS names and IPv6: both ends bind explicitly to IPv4.
            socket.inet_pton(socket.AF_INET, args.bind_ip)
            socket.inet_pton(socket.AF_INET, args.peer_ip)
            return run(args)
        return judge(args)
    except (OSError, ValueError, KeyError, zlib.error) as exc:
        print(f"ERROR {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    mp.freeze_support()
    sys.exit(main())
