#!/usr/bin/env python3
"""Clear a stale active_run so a new run can be armed.

Two firmware rules make this non-obvious (s0c1.c):

* line 269-271: a non-ARM changing command (RESET_RUN/OPEN/CLOSE) is refused with
  STALE unless its `run` equals the board's `active_run`;
* line 273: it is also refused when `cmd <= last_cmd`, and a fresh Controller
  session restarts `cmd` at 1.

So: burn `--bump` QUERY frames through the same Controller to raise the session's
command counter past the board watermark, then RESET_RUN using `--stale-run`
(the run that is still active), which releases it.
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--pc-dir", type=Path, required=True)
    ap.add_argument("--stale-run", required=True,
                    help="the run that is still holding active_run on the boards")
    ap.add_argument("--bump", type=int, default=40)
    ap.add_argument("--log", type=Path, default=Path("D:/FPGA/.tmp/as12_20261213/resume.jsonl"))
    args = ap.parse_args()

    sys.path.insert(0, str(args.pc_dir))
    from dual_uart import Controller

    out: dict = {"stale_run": args.stale_run, "bump": args.bump, "reset": {}, "after": {}}
    ports = json.loads((args.pc_dir / "ports.local.json").read_text(encoding="utf-8"))
    with Controller(ports["ports"], args.log,
                    timeout=ports.get("timeout_seconds", 0.75)) as ctl:
        ctl.connect("A")
        ctl.connect("B")
        # Raise the session command counter with harmless queries.
        for i in range(args.bump):
            ctl.get_status("A" if i % 2 == 0 else "B",
                           "SRC" if i % 2 == 0 else "RELAY", "STATUS")
        for board in ("A", "B"):
            try:
                out["reset"][board] = repr(ctl.reset_run(board, args.stale_run))
            except Exception as exc:                                # noqa: BLE001
                out["reset"][board] = f"{type(exc).__name__}: {exc}"
        for label, board, queue in (("A/SRC", "A", "SRC"),
                                    ("B/RELAY", "B", "RELAY"),
                                    ("B/OUT", "B", "OUT")):
            out["after"][label] = vars(ctl.get_status(board, queue, "STATUS"))

    released = all("Applied" in v or "reset" in v.lower()
                   for v in out["reset"].values())
    clean = all(s["error_flags"] == 0 and s["active"] == 0 for s in out["after"].values())
    out["released"] = released
    out["clean"] = clean
    print(json.dumps(out, ensure_ascii=False, indent=2))
    return 0 if (released and clean) else 1


if __name__ == "__main__":
    raise SystemExit(main())
