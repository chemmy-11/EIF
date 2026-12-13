#!/usr/bin/env python3
"""Warm-up experiment: reset the relay's rx_ipv4 parser before the real frame.

Rationale (all from the delivered RTL):

* `rx_ipv4.sv` keeps `beat` and `good` across frames; they are only cleared on
  `reset` or on a **TLAST** beat. Stray beats while the Aurora link comes up
  therefore shift the beat counter, so the very first frame after configuration
  is always mis-parsed and rejected.
* A rejected frame latches `fault` (`relay_logic.sv:141`), and `fault` also
  disables the relay ingress (`ddr_frame_queue.sv:143`) -> the board is unusable
  until the bitstream is reloaded.
* `reject_base` follows `rejected_a` whenever the relay is **not armed**
  (`relay_logic.sv:140`), so frames sent while unarmed are rejected without
  latching `fault`.

So: send one throwaway frame while board B is still unarmed (parser gets its
TLAST, no fault), then ARM and send the real frame.

Phase W: ARM A only -> open A's META gate -> send META -> close -> RESET_RUN A
         (RESET_RUN clears seen/seen_meta per ddr_frame_queue.sv:97-110).
Phase R: ARM A + B -> open both META gates -> send META -> wait for a real ACK.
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
KIND = {1: "META", 2: "DATA", 3: "ACK", 4: "ERROR"}


def decode_frame(datagram: bytes) -> dict:
    (magic, version, kind, direction, flags, run_bytes, step, mb,
     transfer, index, count, nbytes, crc) = HEADER.unpack(datagram[:HEADER.size])
    if magic != b"GPP2":
        raise ValueError(f"bad magic {magic!r}")
    payload = datagram[HEADER.size:]
    if len(payload) != nbytes:
        raise ValueError("payload length mismatch")
    if crc != (zlib.crc32(datagram[:HEADER.size - 4] + payload) & 0xFFFFFFFF):
        raise ValueError("crc mismatch")
    return {"kind": kind, "kind_name": KIND.get(kind, f"?{kind}"),
            "run_id": run_bytes.rstrip(b"\0").decode("ascii", "replace"),
            "transfer_id": transfer, "segment_index": index,
            "segment_count": count, "payload_len": nbytes, "bytes": len(datagram)}


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--pc-dir", type=Path, required=True)
    ap.add_argument("--vectors", type=Path, required=True)
    ap.add_argument("--case", default="BWD_100B")
    ap.add_argument("--warm-run", default="AS12_WU_R1")
    ap.add_argument("--real-run", required=True)
    ap.add_argument("--transfer-id", type=int, default=9)
    ap.add_argument("--data-frames", type=int, default=1)
    ap.add_argument("--ipv4-bytes", type=int, default=180)
    ap.add_argument("--policy", default="E2E")
    ap.add_argument("--warm-scope-ms", type=int, default=8000)
    ap.add_argument("--real-scope-ms", type=int, default=15000)
    ap.add_argument("--delay-s", type=float, default=1.0)
    ap.add_argument("--ack-timeout", type=float, default=4.0)
    ap.add_argument("--bump", type=int, default=1500)
    ap.add_argument("--self-ip", default="10.10.0.1")
    ap.add_argument("--peer-ip", default="10.10.0.2")
    ap.add_argument("--port", type=int, default=47001)
    ap.add_argument("--log", type=Path, required=True)
    ap.add_argument("--out", type=Path, required=True)
    args = ap.parse_args()

    sys.path.insert(0, str(args.pc_dir))
    from dual_uart import Controller

    case_dir = args.vectors / args.case
    meta_bytes = (case_dir / "META.bin").read_bytes()
    meta_hdr = decode_frame(meta_bytes)

    out: dict = {"warm_run": args.warm_run, "real_run": args.real_run,
                 "meta": meta_hdr, "phases": {}}
    args.log.parent.mkdir(parents=True, exist_ok=True)

    def log(event, **fields):
        rec = {"time_ns": time.monotonic_ns(), "event": event, **fields}
        with args.log.open("a", encoding="utf-8") as fh:
            fh.write(json.dumps(rec, separators=(",", ":"), ensure_ascii=False) + "\n")

    ports = json.loads((args.pc_dir / "ports.local.json").read_text(encoding="utf-8"))
    with Controller(ports["ports"], args.log,
                    timeout=ports.get("timeout_seconds", 0.75)) as ctl:
        ctl.connect("A")
        ctl.connect("B")
        for i in range(args.bump):
            ctl.get_status("A" if i % 2 == 0 else "B",
                           "SRC" if i % 2 == 0 else "RELAY", "STATUS")

        out["phases"]["baseline"] = {
            "A/SRC": vars(ctl.get_status("A", "SRC", "STATUS")),
            "B/RELAY": vars(ctl.get_status("B", "RELAY", "STATUS")),
        }

        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        sock.bind((args.self_ip, args.port))
        peer = (args.peer_ip, args.port)

        def drain(timeout):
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
                    info = {"decode_error": str(exc), "bytes": len(blob)}
                info["from"] = f"{addr[0]}:{addr[1]}"
                seen.append(info)
            return seen

        # ---------------- phase W: unarmed warm-up (board B untouched) -------
        out["phases"]["warm_arm"] = repr(ctl.arm("A", args.warm_run, args.transfer_id,
                                                 args.data_frames, args.ipv4_bytes,
                                                 args.policy))
        log("warm_arm", reply=out["phases"]["warm_arm"])
        with ctl.lock:      # open_gate() insists both boards be reserved; B is
            ctl.reserved.update({("A", args.warm_run), ("B", args.warm_run)})  # deliberately not armed
        out["phases"]["warm_gate"] = repr(
            ctl.open_gate("A", args.warm_run, args.warm_scope_ms, "META"))
        log("warm_gate", reply=out["phases"]["warm_gate"])
        time.sleep(args.delay_s)
        t0 = time.monotonic_ns()
        sock.sendto(meta_bytes, peer)
        log("warm_tx", sent_ns=t0, bytes=len(meta_bytes))
        out["phases"]["warm_rx"] = drain(0.8)
        log("warm_rx", seen=out["phases"]["warm_rx"])
        out["phases"]["warm_close"] = repr(ctl.close_gate("A", args.warm_run))
        time.sleep(0.4)
        out["phases"]["after_warm_A"] = vars(ctl.get_status("A", "SRC", args.warm_run))
        out["phases"]["after_warm_B"] = vars(ctl.get_status("B", "RELAY", "STATUS"))
        log("after_warm", a=out["phases"]["after_warm_A"], b=out["phases"]["after_warm_B"])

        out["warm_no_fault"] = out["phases"]["after_warm_B"]["error_flags"] == 0

        # ---------------- release the warm run on A --------------------------
        try:
            out["phases"]["warm_reset"] = repr(ctl.reset_run("A", args.warm_run))
        except Exception as exc:                                    # noqa: BLE001
            out["phases"]["warm_reset"] = f"{type(exc).__name__}: {exc}"
        log("warm_reset", reply=out["phases"]["warm_reset"])
        time.sleep(0.6)      # let flush && idle clear seen/seen_meta

        # ---------------- phase R: the real frame ----------------------------
        try:
            out["phases"]["real_arm"] = {
                b: repr(v) for b, v in ctl.arm_pair(args.real_run, args.transfer_id,
                                                    args.data_frames, args.ipv4_bytes,
                                                    args.policy).items()
            }
        except Exception as exc:                                    # noqa: BLE001
            out["phases"]["real_arm"] = f"{type(exc).__name__}: {exc}"
            out["verdict"] = "FAIL_REAL_ARM"
            args.out.parent.mkdir(parents=True, exist_ok=True)
            args.out.write_text(json.dumps(out, ensure_ascii=False, indent=2), encoding="utf-8")
            print(json.dumps({"verdict": out["verdict"], "error": out["phases"]["real_arm"]},
                             ensure_ascii=False))
            sock.close()
            return 1
        log("real_arm", reply=out["phases"]["real_arm"])
        time.sleep(0.3)
        out["phases"]["real_gate"] = {
            "A": repr(ctl.open_gate("A", args.real_run, args.real_scope_ms, "META")),
            "B": repr(ctl.open_gate("B", args.real_run, args.real_scope_ms, "META")),
        }
        log("real_gate", reply=out["phases"]["real_gate"])
        time.sleep(args.delay_s)
        t1 = time.monotonic_ns()
        sock.sendto(meta_bytes, peer)
        log("real_tx", sent_ns=t1, bytes=len(meta_bytes))
        out["phases"]["real_rx"] = drain(args.ack_timeout)
        log("real_rx", seen=out["phases"]["real_rx"])
        sock.settimeout(0.2)
        out["phases"]["after_real_A"] = vars(ctl.get_status("A", "SRC", args.real_run))
        out["phases"]["after_real_B"] = vars(ctl.get_status("B", "RELAY", args.real_run))
        log("after_real", a=out["phases"]["after_real_A"], b=out["phases"]["after_real_B"])
        sock.close()

    acks = [r for r in out["phases"]["real_rx"] if isinstance(r, dict) and r.get("kind") == 3]
    out["ack_count"] = len(acks)
    out["checks"] = {
        "warm_frame_did_not_latch_fault": out["warm_no_fault"],
        "real_frame_received_ack": len(acks) > 0,
        "b_still_healthy_after_real": out["phases"]["after_real_B"]["error_flags"] == 0,
        "a_src_reports_clean": out["phases"]["after_real_A"]["error_flags"] == 0,
    }
    out["verdict"] = "PASS" if all(out["checks"].values()) else (
        "WARMUP_OK_REAL_REJECTED" if out["warm_no_fault"] else "FAIL")
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(out, ensure_ascii=False, indent=2), encoding="utf-8")
    print(json.dumps({"verdict": out["verdict"], "checks": out["checks"],
                      "ack_count": out["ack_count"],
                      "warm_rx": out["phases"]["warm_rx"],
                      "real_rx": out["phases"]["real_rx"],
                      "after_real_B": out["phases"]["after_real_B"],
                      "report": str(args.out)}, ensure_ascii=False, indent=2))
    return 0 if out["verdict"] == "PASS" else 1


if __name__ == "__main__":
    raise SystemExit(main())
