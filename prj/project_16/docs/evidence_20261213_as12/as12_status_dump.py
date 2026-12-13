#!/usr/bin/env python3
"""Read-only S0C1 status/events dump for both boards (no state change).

Only uses QUERIES verbs (PING / STATUS / READ_EVENTS), which dual_uart marks as
non-changing, so no run is armed or retired by running this.
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--pc-dir", type=Path, required=True)
    ap.add_argument("--run", default="STATUS")
    ap.add_argument("--out", type=Path)
    args = ap.parse_args()

    sys.path.insert(0, str(args.pc_dir))
    from dual_uart import Controller

    dump = {"run": args.run}
    ports = json.loads((args.pc_dir / "ports.local.json").read_text(encoding="utf-8"))
    with Controller(ports["ports"], Path(args.out).with_suffix(".jsonl"),
                    timeout=ports.get("timeout_seconds", 0.75)) as ctl:
        dump["ports"] = {"A": ctl.connect("A"), "B": ctl.connect("B")}
        dump["status"] = {
            "A/SRC": vars(ctl.get_status("A", "SRC", args.run)),
            "B/RELAY": vars(ctl.get_status("B", "RELAY", args.run)),
            "B/OUT": vars(ctl.get_status("B", "OUT", args.run)),
        }
        events = {}
        for label, board, run in (("A", "A", args.run), ("B", "B", args.run)):
            try:
                events[label] = list(ctl.read_events(board, run))
            except Exception as exc:                                # noqa: BLE001
                events[label] = [{"error": f"{type(exc).__name__}: {exc}"}]
        dump["events"] = events

    text = json.dumps(dump, ensure_ascii=False, indent=2)
    print(text)
    if args.out:
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(text, encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
