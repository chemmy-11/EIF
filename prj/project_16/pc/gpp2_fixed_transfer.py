"""GPP2/v1 host sender and receiver for one reserved, frozen BWD transfer."""
from __future__ import annotations

import argparse
from dataclasses import dataclass
import hashlib
import ipaddress
import json
import math
from pathlib import Path
import socket
import struct
import sys
import time
import zlib

MANIFEST_SHA256 = "b5212bd8d7754df3c143c0e34b3e453f510d75f3d4cd4fce849c170e51b2d6b4"
VECTOR_COMMIT = "110265b335030fcbd3c9574a1f551858b16c9f6d"
CASES = ("BWD_short_1B", "BWD_100B", "BWD_32KiB", "BWD_64KiB")
HEADER = struct.Struct("!4sBBBB16sIIIIIII")
META, DATA, ACK = 1, 2, 3
META_INDEX = 0xFFFFFFFF
MAX_DATAGRAM = 1200
Endpoint = tuple[str, int]


def sha256(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


@dataclass(frozen=True)
class Packet:
    kind: int
    key: tuple
    index: int
    count: int
    payload: bytes


def parse(raw: bytes) -> Packet:
    if not HEADER.size <= len(raw) <= MAX_DATAGRAM:
        raise ValueError("invalid GPP2 datagram size")
    magic, version, kind, direction, flags, run, step, mb, transfer, index, count, size, crc = (
        HEADER.unpack_from(raw)
    )
    if (magic, version, direction, flags) != (b"GPP2", 1, 2, 0) or kind not in (META, DATA, ACK):
        raise ValueError("invalid GPP2 BWD envelope")
    payload = raw[HEADER.size:]
    if size != len(payload) or zlib.crc32(raw[:HEADER.size - 4] + payload) != crc:
        raise ValueError("invalid GPP2 length or CRC")
    return Packet(kind, (run, step, mb, transfer, direction), index, count, payload)


@dataclass(frozen=True)
class Vector:
    case: str
    transfer: int
    expected_bytes: int
    expected_sha: str
    meta: bytes
    data: tuple[bytes, ...]
    meta_ack: bytes
    data_acks: tuple[bytes, ...]

    @property
    def arm(self) -> tuple[int, int, int]:
        return self.transfer, len(self.data), sum(len(raw) + 28 for raw in self.data)


def load_vector(root: Path, case: str) -> Vector:
    manifest_raw = (root / "manifest.json").read_bytes()
    if sha256(manifest_raw) != MANIFEST_SHA256:
        raise ValueError("manifest bytes differ from the frozen commit")
    if case not in CASES:
        raise ValueError(f"unsupported vector {case}")
    spec = next(row for row in json.loads(manifest_raw)["cases"] if row["case"] == case)
    transfer, count = spec["transfer_id"], spec["data_segments"]
    files = {entry["path"]: entry for entry in spec["packets"]}

    def load(name: str) -> bytes:
        raw = (root / case / name).read_bytes()
        entry = files[f"test_vectors/{case}/{name}"]
        if (len(raw), sha256(raw)) != (entry["bytes"], entry["sha256"]):
            raise ValueError(f"frozen packet mismatch: {name}")
        return raw

    meta, meta_ack = load("META.bin"), load("ACK_META.bin")
    data = tuple(load(f"DATA_{i:04d}.bin") for i in range(count))
    data_acks = tuple(load(f"ACK_{i:04d}.bin") for i in range(count))
    header = parse(meta)
    if (header.kind, header.key[3], header.index, header.count) != (META, transfer, META_INDEX, count):
        raise ValueError("META disagrees with the manifest")
    meta_info = json.loads(header.payload)
    expected = (spec["payload_bytes"], spec["payload_sha256"])
    if (meta_info["nbytes"], meta_info["sha256"]) != expected:
        raise ValueError("META size or hash disagrees with the manifest")

    def verify(raw: bytes, kind: int, index: int) -> bytes:
        packet = parse(raw)
        if (packet.kind, packet.key, packet.index, packet.count) != (kind, header.key, index, count):
            raise ValueError("frozen packet key mismatch")
        if kind == ACK and packet.payload:
            raise ValueError("nonempty ACK")
        return packet.payload

    verify(meta_ack, ACK, META_INDEX)
    for i, raw in enumerate(data_acks):
        verify(raw, ACK, i)
    payload = b"".join(verify(raw, DATA, i) for i, raw in enumerate(data))
    if (len(payload), sha256(payload)) != expected:
        raise ValueError("frozen DATA reassembly mismatch")
    return Vector(case, transfer, *expected, meta, data, meta_ack, data_acks)


def read_before(sock: socket.socket, deadline: float) -> tuple[bytes, Endpoint]:
    remaining = deadline - time.monotonic()
    if remaining <= 0:
        raise TimeoutError("absolute deadline expired")
    sock.settimeout(remaining)
    return sock.recvfrom(65535)


def log_packet(log, event: str, raw: bytes, **fields) -> None:
    log(event, length=len(raw), sha256=sha256(raw), **fields)


def send_vector(
    sock: socket.socket, peer: Endpoint, vector: Vector, log, *,
    meta_timeout: float, data_timeout: float, pace: float = 0,
) -> dict:
    """Caller must reserve the queues and enable the META path before sending."""
    log("tx_begin", peer=peer, arm=vector.arm, meta_timeout_s=meta_timeout,
        data_timeout_s=data_timeout, pace_s=pace, retries=0)
    deadline = time.monotonic() + meta_timeout
    sock.settimeout(meta_timeout)
    sock.sendto(vector.meta, peer)
    log_packet(log, "tx_meta", vector.meta)
    while True:
        try:
            raw, addr = read_before(sock, deadline)
        except TimeoutError as exc:
            raise TimeoutError("META ACK absent; zero DATA submitted") from exc
        if addr == peer and raw == vector.meta_ack:
            log_packet(log, "rx_meta_ack", raw, peer=addr)
            break
        log_packet(log, "ignored_before_meta_ack", raw, peer=addr)

    # One admitted transfer, one credit for each frozen DATA fragment.
    # Start the DATA completion budget at the first submission.
    deadline = time.monotonic() + data_timeout
    for i, raw in enumerate(vector.data):
        if i and pace:
            remaining = deadline - time.monotonic()
            if remaining <= pace:
                raise TimeoutError(f"DATA deadline elapsed after {i} submissions")
            time.sleep(pace)
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise TimeoutError(f"DATA deadline elapsed after {i} submissions")
        sock.settimeout(remaining)
        sock.sendto(raw, peer)
        log_packet(log, "tx_data", raw, index=i)
    log("tx_all_data", count=len(vector.data))

    ack_index = {raw: i for i, raw in enumerate(vector.data_acks)}
    pending = set(range(len(vector.data)))
    while pending:
        try:
            raw, addr = read_before(sock, deadline)
        except TimeoutError as exc:
            log("data_ack_timeout", missing=sorted(pending))
            raise TimeoutError(f"DATA ACKs missing: {sorted(pending)}; end this run") from exc
        i = ack_index.get(raw)
        if addr == peer and i is not None:
            if i in pending:
                pending.remove(i)
                log_packet(log, "rx_data_ack", raw, index=i, peer=addr)
        else:
            log_packet(log, "ignored_after_data", raw, peer=addr)
    result = dict(data_sent=len(vector.data), data_acks=len(vector.data), retries=0,
                  transfer_id=vector.transfer, payload_sha256=vector.expected_sha)
    log("tx_complete", **result)
    return result


def receive_vector(
    sock: socket.socket, peer: Endpoint, vector: Vector, log, *, timeout: float,
) -> dict:
    """Validate each matching datagram before sending its GPP2 ACK."""
    deadline = time.monotonic() + timeout
    meta_seen = False
    seen: dict[int, bytes] = {}
    duplicates = 0
    log("rx_ready", bind=sock.getsockname(), peer=peer, transfer_id=vector.transfer)
    while True:
        raw, addr = read_before(sock, deadline)
        if addr != peer:
            log_packet(log, "rx_ignored", raw, reason="peer", peer=addr)
            continue
        if raw == vector.meta:
            meta_seen = True
            log_packet(log, "rx_meta_valid", raw)
            sock.sendto(vector.meta_ack, peer)
            log_packet(log, "tx_meta_ack", vector.meta_ack)
            continue
        try:
            packet = parse(raw)
            if (not meta_seen or packet.kind != DATA or packet.index >= len(vector.data)
                    or raw != vector.data[packet.index]):
                raise ValueError("DATA does not match the admitted frozen vector")
        except ValueError as exc:
            log_packet(log, "rx_ignored", raw, reason=str(exc))
            continue

        i = packet.index
        if i in seen:
            duplicates += 1
        seen[i] = packet.payload
        log_packet(log, "rx_data_valid", raw, index=i, unique=len(seen))
        if len(seen) == len(vector.data):
            # Complete and validate before the last outstanding ACK goes out.
            payload = b"".join(seen[idx] for idx in range(len(seen)))
            if (len(payload), sha256(payload)) != (vector.expected_bytes, vector.expected_sha):
                raise ValueError("reassembled payload differs from the frozen vector")
        ack = vector.data_acks[i]
        sock.sendto(ack, peer)
        log_packet(log, "tx_data_ack", ack, index=i)
        if len(seen) == len(vector.data):
            result = dict(data_received=len(seen), duplicates=duplicates, payload_bytes=len(payload),
                          transfer_id=vector.transfer, payload_sha256=sha256(payload))
            log("rx_complete", **result)
            return result


def endpoint(value: str) -> Endpoint:
    try:
        host, port_text = value.rsplit(":", 1)
        address = str(ipaddress.IPv4Address(host))
        port = int(port_text)
        if not 1 <= port <= 65535:
            raise ValueError
        return address, port
    except ValueError as exc:
        raise argparse.ArgumentTypeError("expected IPv4:port (port 1..65535)") from exc


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("mode", choices=("inspect", "send", "receive"))
    ap.add_argument("--vectors", type=Path, required=True)
    ap.add_argument("--case", choices=CASES, default="BWD_64KiB")
    ap.add_argument("--bind", type=endpoint)
    ap.add_argument("--peer", type=endpoint)
    ap.add_argument("--log", type=Path)
    ap.add_argument("--meta-timeout-s", type=float)
    ap.add_argument("--data-timeout-s", type=float)
    ap.add_argument("--receive-timeout-s", type=float)
    ap.add_argument("--pace-ms", type=float, default=0)
    args = ap.parse_args()
    if args.mode != "inspect":
        if args.bind is None or args.peer is None or args.log is None:
            ap.error("send/receive require --bind, --peer, and --log")
        timeouts = ((args.meta_timeout_s, args.data_timeout_s) if args.mode == "send"
                    else (args.receive_timeout_s,))
        if any(v is None or not math.isfinite(v) or v <= 0 for v in timeouts):
            ap.error("supply finite positive timeouts for the selected mode")
        if not math.isfinite(args.pace_ms) or args.pace_ms < 0:
            ap.error("--pace-ms must be finite and nonnegative")
    vector = load_vector(args.vectors, args.case)
    if args.mode == "inspect":
        print(json.dumps(dict(case=vector.case, vector_commit=VECTOR_COMMIT, arm=vector.arm,
                              minimum_slots=len(vector.data) + 1, payload_sha256=vector.expected_sha)))
        return 0
    args.log.parent.mkdir(parents=True, exist_ok=True)
    with args.log.open("x", encoding="utf-8") as f, socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        def log(event, **data):
            f.write(json.dumps(dict(event=event, mono_ns=time.monotonic_ns(), **data)) + "\n")
            f.flush()
            if event == "rx_ready":
                print(json.dumps(dict(event=event, **data)), flush=True)

        try:
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 1 << 20)
            sock.bind(args.bind)
            log("vector", case=vector.case, vector_commit=VECTOR_COMMIT, arm=vector.arm,
                peer=args.peer, local=sock.getsockname())
            if args.mode == "send":
                outcome = send_vector(sock, args.peer, vector, log, meta_timeout=args.meta_timeout_s,
                                      data_timeout=args.data_timeout_s, pace=args.pace_ms / 1000)
            else:
                outcome = receive_vector(sock, args.peer, vector, log, timeout=args.receive_timeout_s)
        except (OSError, ValueError) as exc:
            log("failed", reason=str(exc))
            print(str(exc), file=sys.stderr)
            return 1
    print(json.dumps(outcome))
    return 0


if __name__ == "__main__":
    sys.exit(main())
