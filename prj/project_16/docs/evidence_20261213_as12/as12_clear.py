#!/usr/bin/env python3
"""Release whatever run each board still holds, tolerating an unreachable board.

The firmware answers RESET_RUN with STALE unless the run equals the board's own
`active_run` (s0c1.c:269-271) *and* `cmd > last_cmd` (s0c1.c:273). The command
counter is per-Controller-session and restarts at 1, so this script first burns
QUERY frames to lift it above the watermark.

A board that is being reflashed (MicroBlaze in reset) simply will not answer; it
is reported as unreachable instead of aborting the run.
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--pc-dir", type=Path, required=True)
    ap.add_argument("--candidates", nargs="+", required=True)
    ap.add_argument("--bump", type=int, default=1000)
    ap.add_argument("--log", type=Path, default=Path("D:/FPGA/.tmp/as12_20261213/clear.jsonl"))
    args = ap.parse_args()

    sys.path.insert(0, str(args.pc_dir))
    from dual_uart import Controller

    out: dict = {"candidates": args.candidates, "reachable": {}, "released": {}, "status": {}}
    ports = json.loads((args.pc_dir / "ports.local.json").read_text(encoding="utf-8"))
    with Controller(ports["ports"], args.log,
                    timeout=ports.get("timeout_seconds", 0.75)) as ctl:
        for board in ("A", "B"):
            try:
                ctl.connect(board)
                out["reachable"][board] = True
            except Exception as exc:                                # noqa: BLE001
                out["reachable"][board] = f"unreachable: {type(exc).__name__}"

        live = [b for b in ("A", "B") if out["reachable"][b] is True]
        if not live:
            print(json.dumps(out, ensure_ascii=False, indent=2))
            return 2

        # Raise the session command counter using only reachable boards.
        for i in range(args.bump):
            board = live[i % len(live)]
            try:
                ctl.get_status(board, "SRC" if board == "A" else "RELAY", "STATUS")
            except Exception:                                       # noqa: BLE001
                pass

        for board in live:
            out["released"][board] = {}
            for run in args.candidates:
                try:
                    reply = repr(ctl.reset_run(board, run))
                    out["released"][board][run] = reply
                    if "Applied" in reply:
                        break
                except Exception as exc:                            # noqa: BLE001
                    out["released"][board][run] = f"{type(exc).__name__}: {exc}"

        for label, board, queue in (("A/SRC", "A", "SRC"),
                                    ("B/RELAY", "B", "RELAY"),
                                    ("B/OUT", "B", "OUT")):
            if out["reachable"].get(board) is not True:
                out["status"][label] = "unreachable"
                continue
            try:
                out["status"][label] = vars(ctl.get_status(board, queue, "STATUS"))
            except Exception as exc:                                # noqa: BLE001
                out["status"][label] = f"{type(exc).__name__}: {exc}"

    out["boards_released"] = {
        b: any("Applied" in v for v in out["released"].get(b, {}).values())
        for b in out["released"]
    }
    # A board counts as usable when it is reachable, released, and reports no
    # error flags. Unreachable boards are explicitly excluded from the verdict.
    usable = {}
    for b in live:
        st = [out["status"][k] for k in ("A/SRC",) if b == "A"] or \
             [out["status"][k] for k in ("B/RELAY", "B/OUT") if b == "B"]
        ok = out["boards_released"].get(b, False) and all(
            isinstance(s, dict) and s["error_flags"] == 0 for s in st)
        usable[b] = ok
    out["usable"] = usable
    print(json.dumps(out, ensure_ascii=False, indent=2))
    return 0 if all(usable.values()) else 1


if __name__ == "__main__":
    raise SystemExit(main())
