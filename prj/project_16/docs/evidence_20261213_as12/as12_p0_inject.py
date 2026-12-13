#!/usr/bin/env python3
"""AS1/AS2 P0 frozen-frame injector with S0C1 gate control (PC1 side).

Scope and honesty note
----------------------
This tool **injects the frozen test vectors** (META/DATA .bin produced by the
frozen GPP2/v1 package) onto PC1's GE1 while driving the two PL gates through
the S0C1 UART protocol. It is an *injection* path, not the formal reliable-UDP
sender; per the 2026-12-13 work order it must be reported as such and cannot
stand in for a formal sender validation.

Wire format (frozen package, verified byte-for-byte):
  GPP2 | ver=1 | kind(1=META,2=DATA,3=ACK) | dir(1=FWD,2=BWD) | flags
        | run[16] | step | microbatch | transfer_id
        | segment_index | segment_count | payload_len | crc32   = 52 B header

Control plane: dual_uart.Controller over COM6 (A/G1) and COM7 (B/G2).
PC1 owns both UARTs, so both gates are driven from here.

Exit codes: 0 = all requested checks passed, 1 = a check failed, 2 = usage/setup.
"""
from __future__ import annotations

import argparse
import json
import socket
import struct
import sys
import time
import zlib
from pathlib import Path

HEADER = struct.Struct("!4sBBBB16sIIIIIII")
MAGIC = b"GPP2"
KIND = {1: "META", 2: "DATA", 3: "ACK", 4: "ERROR"}
DIRECTION = {1: "FWD", 2: "BWD"}


def decode_frame(datagram: bytes) -> dict:
    """Decode a GPP2/v1 datagram; raises ValueError on any inconsistency."""
    if len(datagram) < HEADER.size:
        raise ValueError(f"short datagram {len(datagram)}B")
    (magic, version, kind, direction, flags, run_bytes, step, mb,
     transfer, index, count, nbytes, crc) = HEADER.unpack(datagram[:HEADER.size])
    if magic != MAGIC:
        raise ValueError(f"bad magic {magic!r}")
    if version != 1:
        raise ValueError(f"bad version {version}")
    payload = datagram[HEADER.size:]
    if len(payload) != nbytes:
        raise ValueError(f"payload len {len(payload)} != header {nbytes}")
    actual = zlib.crc32(datagram[:HEADER.size - 4] + payload) & 0xFFFFFFFF
    if crc != actual:
        raise ValueError(f"crc32 {crc:08x} != computed {actual:08x}")
    run_id = run_bytes.rstrip(b"\0").decode("ascii", "replace")
    return {
        "kind": kind,
        "kind_name": KIND.get(kind, f"?{kind}"),
        "direction": DIRECTION.get(direction, f"?{direction}"),
        "run_id": run_id,
        "step": step,
        "microbatch": mb,
        "transfer_id": transfer,
        "segment_index": index,
        "segment_count": count,
        "payload_len": nbytes,
        "crc32": f"{crc:08X}",
        "total_len": len(datagram),
    }


class Journal:
    def __init__(self, path: Path):
        self.path = path
        self.path.parent.mkdir(parents=True, exist_ok=True)

    def write(self, event: str, **fields):
        rec = {"time_ns": time.monotonic_ns(), "event": event, **fields}
        with self.path.open("a", encoding="utf-8") as fh:
            fh.write(json.dumps(rec, separators=(",", ":"), ensure_ascii=False) + "\n")
        return rec


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--pc-dir", type=Path, required=True,
                    help="directory holding dual_uart.py / s0c1.py / ports.local.json")
    ap.add_argument("--vectors", type=Path, required=True, help="frozen test_vectors root")
    ap.add_argument("--case", default="BWD_100B")
    ap.add_argument("--run", required=True)
    ap.add_argument("--transfer-id", type=int, required=True)
    ap.add_argument("--data-frames", type=int, required=True)
    ap.add_argument("--ipv4-bytes", type=int, required=True)
    ap.add_argument("--policy", default="E2E", choices=["E2E", "SNF"])
    ap.add_argument("--meta-scope-ms", type=int, default=3000)
    ap.add_argument("--data-scope-ms", type=int, default=6000)
    ap.add_argument("--self-ip", default="10.10.0.1")
    ap.add_argument("--peer-ip", default="10.10.0.2")
    ap.add_argument("--port", type=int, default=47001)
    ap.add_argument("--ack-timeout", type=float, default=3.0)
    ap.add_argument("--settle-s", type=float, default=0.4)
    ap.add_argument("--delay-s", type=float, default=0.0,
                    help="sleep after both gates are open and before the first frame; "
                         "used to rule out an ARM cross-domain sync race on the peer board")
    ap.add_argument("--meta-only", action="store_true",
                    help="send META only and stop (narrow ingress test); no DATA phase")
    ap.add_argument("--skip-arm", action="store_true",
                    help="the boards were already ARMed out of band for this run; "
                         "mark the reservation locally instead of sending ARM again "
                         "(a second ARM for the same run would answer BUSY)")
    ap.add_argument("--bump", type=int, default=0,
                    help="send N harmless STATUS queries first so this session's "
                         "command counter exceeds the board watermark; required when "
                         "the board has already seen a higher cmd from an earlier "
                         "session (s0c1.c:273 rejects cmd<=last_cmd as STALE)")
    ap.add_argument("--log", type=Path, required=True)
    ap.add_argument("--out", type=Path, required=True)
    ap.add_argument("--dry-run", action="store_true",
                    help="connect + status + vector checks only; no ARM/OPEN/send")
    args = ap.parse_args()

    sys.path.insert(0, str(args.pc_dir))
    from dual_uart import Controller          # noqa: E402

    journal = Journal(args.log)
    report: dict = {
        "tool": "as12_p0_inject",
        "mode": "frozen-injection",
        "run": args.run,
        "case": args.case,
        "transfer_id": args.transfer_id,
        "data_frames": args.data_frames,
        "ipv4_bytes": args.ipv4_bytes,
        "policy": args.policy,
        "self": f"{args.self_ip}:{args.port}",
        "peer": f"{args.peer_ip}:{args.port}",
        "started": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
    }

    # ---- 1. vector files -------------------------------------------------
    case_dir = args.vectors / args.case
    meta_path = case_dir / "META.bin"
    data_paths = sorted(case_dir.glob("DATA_*.bin"))
    payload_path = case_dir / "expected_payload.bin"
    for p in [meta_path, payload_path, *data_paths]:
        if not p.is_file():
            print(f"SETUP_FAIL missing {p}")
            return 2
    if len(data_paths) != args.data_frames:
        print(f"SETUP_FAIL case has {len(data_paths)} DATA files, "
              f"--data-frames says {args.data_frames}")
        return 2

    import hashlib
    expected_sha = hashlib.sha256(payload_path.read_bytes()).hexdigest()
    meta_bytes = meta_path.read_bytes()
    data_bytes = [p.read_bytes() for p in data_paths]
    meta_hdr = decode_frame(meta_bytes)
    data_hdrs = [decode_frame(b) for b in data_bytes]

    report["vectors"] = {
        "dir": str(case_dir),
        "expected_payload_sha256": expected_sha,
        "expected_payload_bytes": payload_path.stat().st_size,
        "meta": {**meta_hdr, "file_bytes": len(meta_bytes)},
        "data": [{**h, "file_bytes": len(b)} for h, b in zip(data_hdrs, data_bytes)],
    }
    journal.write("vectors_loaded", case=args.case, expected_sha=expected_sha,
                  meta_len=len(meta_bytes), data_count=len(data_bytes))

    for h in [meta_hdr, *data_hdrs]:
        if h["run_id"] != meta_hdr["run_id"]:
            print("SETUP_FAIL run_id differs between frozen frames")
            return 2
        if h["transfer_id"] != args.transfer_id:
            print(f"SETUP_WARN frame transfer_id={h['transfer_id']} != "
                  f"--transfer-id={args.transfer_id}")

    # ---- 2. control plane ------------------------------------------------
    ports_cfg = json.loads((args.pc_dir / "ports.local.json").read_text(encoding="utf-8"))
    results: dict = {"checks": {}}
    with Controller(ports_cfg["ports"], args.log,
                    timeout=ports_cfg.get("timeout_seconds", 0.75)) as ctl:
        port_a = ctl.connect("A")
        port_b = ctl.connect("B")
        results["ports"] = {"A": port_a, "B": port_b}
        journal.write("connected", a=port_a, b=port_b)
        for i in range(args.bump):
            ctl.get_status("A" if i % 2 == 0 else "B",
                           "SRC" if i % 2 == 0 else "RELAY", "STATUS")
        if args.bump:
            journal.write("cmd_bumped", count=args.bump)

        def snapshot(tag):
            snap = {
                "A/SRC": vars(ctl.get_status("A", "SRC", args.run)),
                "B/RELAY": vars(ctl.get_status("B", "RELAY", args.run)),
                "B/OUT": vars(ctl.get_status("B", "OUT", args.run)),
            }
            journal.write("status", tag=tag, **snap)
            return snap

        results["status_before"] = snapshot("before")
        if args.dry_run:
            results["verdict"] = "DRY_RUN_OK"
            print(json.dumps({"verdict": "DRY_RUN_OK", "ports": results["ports"],
                              "status": results["status_before"]},
                             ensure_ascii=False, indent=2))
            args.out.parent.mkdir(parents=True, exist_ok=True)
            args.out.write_text(json.dumps({**report, **results}, ensure_ascii=False,
                                           indent=2), encoding="utf-8")
            return 0

        # ---- 3. UDP endpoint --------------------------------------------
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            sock.bind((args.self_ip, args.port))
        except OSError as exc:
            print(f"SETUP_FAIL cannot bind {args.self_ip}:{args.port} -> {exc}")
            return 2
        peer = (args.peer_ip, args.port)

        def drain(expect_kind, expect_index, timeout):
            """Collect datagrams until the wanted ACK shows up or we time out."""
            deadline = time.monotonic() + timeout
            seen = []
            while time.monotonic() < deadline:
                sock.settimeout(max(0.05, deadline - time.monotonic()))
                try:
                    blob, addr = sock.recvfrom(4096)
                except socket.timeout:
                    break
                try:
                    info = decode_frame(blob)
                except ValueError as exc:
                    seen.append({"from": f"{addr[0]}:{addr[1]}", "decode_error": str(exc),
                                 "bytes": len(blob)})
                    continue
                info["from"] = f"{addr[0]}:{addr[1]}"
                seen.append(info)
                if info["kind"] == expect_kind and info["segment_index"] == expect_index:
                    return info, seen
            return None, seen

        # ---- 4. reserve --------------------------------------------------
        if args.skip_arm:
            # The boards were ARMed in a previous session (reply captured as
            # APPLIED). open_gate() consults Controller.reserved, which is
            # per-session, so re-declare it here rather than re-sending ARM.
            with ctl.lock:
                ctl.reserved.update({("A", args.run), ("B", args.run)})
            results["arm"] = {"skipped": "armed out of band; reservation re-declared locally"}
            journal.write("arm_skipped", run=args.run)
        else:
            try:
                arm = ctl.arm_pair(args.run, args.transfer_id, args.data_frames,
                                   args.ipv4_bytes, args.policy)
            except Exception as exc:                               # noqa: BLE001
                results["arm_error"] = f"{type(exc).__name__}: {exc}"
                journal.write("arm_failed", detail=results["arm_error"])
                results["verdict"] = "FAIL_ARM"
                args.out.parent.mkdir(parents=True, exist_ok=True)
                args.out.write_text(json.dumps({**report, **results}, ensure_ascii=False,
                                               indent=2), encoding="utf-8")
                print(json.dumps({"verdict": "FAIL_ARM", "error": results["arm_error"]},
                                 ensure_ascii=False))
                return 1
            results["arm"] = {k: repr(v) for k, v in arm.items()}
            journal.write("armed", reply=results["arm"])

        # ---- 5. META window ---------------------------------------------
        results["meta_gate"] = {
            "A": repr(ctl.open_gate("A", args.run, args.meta_scope_ms, "META")),
            "B": repr(ctl.open_gate("B", args.run, args.meta_scope_ms, "META")),
        }
        journal.write("meta_gate_open", **results["meta_gate"])
        if args.delay_s > 0:
            journal.write("delay_before_send", seconds=args.delay_s)
            time.sleep(args.delay_s)
        t_send = time.monotonic_ns()
        sock.sendto(meta_bytes, peer)
        journal.write("tx", kind="META", bytes=len(meta_bytes), sent_ns=t_send)
        ack_meta, seen_meta = drain(3, meta_hdr["segment_index"], args.ack_timeout)
        results["meta_ack"] = ack_meta
        results["meta_seen"] = seen_meta
        journal.write("meta_ack", ack=ack_meta, seen=seen_meta,
                      latency_ms=None if ack_meta is None
                      else round((time.monotonic_ns() - t_send) / 1e6, 3))

        if args.meta_only:
            # Narrow ingress test: leave the window to expire on its own so the
            # peer observation window is not truncated by an early CLOSE.
            results["narrow_test"] = True
            time.sleep(args.settle_s)
            results["status_after"] = snapshot("after_meta_only")
            results["checks"] = {"meta_ack_received": ack_meta is not None}
            results["verdict"] = "META_ONLY_DONE"
            report.update(results)
            args.out.parent.mkdir(parents=True, exist_ok=True)
            args.out.write_text(json.dumps(report, ensure_ascii=False, indent=2),
                                encoding="utf-8")
            print(json.dumps({"verdict": "META_ONLY_DONE", "meta_ack": ack_meta,
                              "seen": seen_meta, "report": str(args.out)},
                             ensure_ascii=False, indent=2))
            sock.close()
            return 0 if ack_meta is not None else 1

        for board in ("A", "B"):
            results.setdefault("close_meta", {})[board] = repr(ctl.close_gate(board, args.run))
        time.sleep(args.settle_s)

        # ---- 6. DATA window ---------------------------------------------
        results["data_gate"] = {
            "A": repr(ctl.open_gate("A", args.run, args.data_scope_ms, "DATA")),
            "B": repr(ctl.open_gate("B", args.run, args.data_scope_ms, "DATA")),
        }
        journal.write("data_gate_open", **results["data_gate"])
        acks = []
        for blob, hdr in zip(data_bytes, data_hdrs):
            t_send = time.monotonic_ns()
            sock.sendto(blob, peer)
            journal.write("tx", kind="DATA", index=hdr["segment_index"],
                          bytes=len(blob), sent_ns=t_send)
            ack, seen = drain(3, hdr["segment_index"], args.ack_timeout)
            acks.append({"index": hdr["segment_index"], "ack": ack, "seen": seen,
                         "latency_ms": None if ack is None
                         else round((time.monotonic_ns() - t_send) / 1e6, 3)})
        results["data_acks"] = acks
        for board in ("A", "B"):
            results.setdefault("close_data", {})[board] = repr(ctl.close_gate(board, args.run))
        sock.close()
        time.sleep(args.settle_s)

        results["status_after"] = snapshot("after")

        # ---- 7. events ---------------------------------------------------
        events = {}
        for board in ("A", "B"):
            try:
                events[board] = list(ctl.read_events(board, args.run))
            except Exception as exc:                               # noqa: BLE001
                events[board] = [{"error": f"{type(exc).__name__}: {exc}"}]
            journal.write("events", board=board, count=len(events[board]))
        results["events"] = events

    # ---- 8. verdict -----------------------------------------------------
    checks = {
        "meta_ack_received": results.get("meta_ack") is not None,
        "all_data_acks_received": all(a["ack"] is not None for a in results.get("data_acks", [])),
        "no_error_frames": not any(
            (s or {}).get("kind") == 4
            for s in [results.get("meta_ack"), *(a["ack"] for a in results.get("data_acks", []))]
        ),
    }
    results["checks"] = checks
    results["verdict"] = "PASS" if all(checks.values()) else "FAIL"
    report.update(results)
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
    journal.write("verdict", verdict=results["verdict"], checks=checks)
    print(json.dumps({"verdict": results["verdict"], "checks": checks,
                      "meta_ack": results.get("meta_ack"),
                      "data_ack_count": sum(1 for a in results.get("data_acks", [])
                                            if a["ack"] is not None),
                      "report": str(args.out)}, ensure_ascii=False, indent=2))
    return 0 if results["verdict"] == "PASS" else 1


if __name__ == "__main__":
    raise SystemExit(main())
