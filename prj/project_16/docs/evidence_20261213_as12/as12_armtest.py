#!/usr/bin/env python3
"""Arm both boards for one run, reporting each board's reply separately.

Uses the public Controller.arm() per board instead of arm_pair() so that a
failure on one board does not trigger arm_pair's cleanup, which would send
RESET_RUN for the same run and retire it (s0c1.c:277 makes retired runs
permanently unusable -> later ARM replies STALE).
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--pc-dir", type=Path, required=True)
    ap.add_argument("--run", required=True)
    ap.add_argument("--transfer-id", type=int, default=9)
    ap.add_argument("--data-frames", type=int, default=1)
    ap.add_argument("--ipv4-bytes", type=int, default=180)
    ap.add_argument("--policy", default="E2E")
    ap.add_argument("--bump", type=int, default=40)
    ap.add_argument("--out", type=Path)
    args = ap.parse_args()

    sys.path.insert(0, str(args.pc_dir))
    from dual_uart import Controller

    result: dict = {"run": args.run, "arm": {}, "status": {}}
    ports = json.loads((args.pc_dir / "ports.local.json").read_text(encoding="utf-8"))
    with Controller(ports["ports"], Path("D:/FPGA/.tmp/as12_20261213/armtest.jsonl"),
                    timeout=ports.get("timeout_seconds", 0.75)) as ctl:
        ctl.connect("A")
        ctl.connect("B")
        for i in range(args.bump):
            ctl.get_status("A" if i % 2 == 0 else "B",
                           "SRC" if i % 2 == 0 else "RELAY", "STATUS")
        for board in ("A", "B"):
            try:
                result["arm"][board] = repr(ctl.arm(board, args.run, args.transfer_id,
                                                   args.data_frames, args.ipv4_bytes,
                                                   args.policy))
            except Exception as exc:                                # noqa: BLE001
                result["arm"][board] = f"{type(exc).__name__}: {exc}"
        for label, board, queue in (("A/SRC", "A", "SRC"),
                                    ("B/RELAY", "B", "RELAY"),
                                    ("B/OUT", "B", "OUT")):
            result["status"][label] = vars(ctl.get_status(board, queue, args.run))

    ok = all("Applied" in v for v in result["arm"].values())
    result["armed"] = ok
    text = json.dumps(result, ensure_ascii=False, indent=2)
    print(text)
    if args.out:
        args.out.write_text(text, encoding="utf-8")
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
