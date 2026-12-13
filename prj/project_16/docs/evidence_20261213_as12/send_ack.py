#!/usr/bin/env python3
"""Send the frozen business ACK frames back toward PC1 through the relay tunnel.

Why this exists
----------------
The relay board does **not** answer on its own. Reading the delivered RTL:

* `relay_logic.sv:88` `ge_ack` parses frames arriving on the relay's GE1, i.e.
  frames sent by the PC2 host;
* `relay_logic.sv:92` `return_path ge_c` then pushes them out of the C port, so
  they travel L2 -> B -> A -> the source board's `ack_path`, which re-emits them
  on GE1 toward PC1.

So the "real business ACK" is host-generated: PC2 has to transmit it. Nothing in
the kit did that, which is why `ack_frames` stayed 0 and PC1 never saw a reply.

Frame format expected by `ack_path.sv` (verified against the RTL, not guessed)
----------------------------------------------------------------------------
The ACK must arrive as an IPv4 datagram of **exactly 80 bytes** (20 IP + 8 UDP +
52 GPP2), i.e. 10 full 8-byte beats with keep=0xFF on the last one:

  beat 0: 45 00 00 50 ; (b6 & 0xBF) == 0 ; b7 == 0
  beat 1: b9 = 17 (UDP) ; b12..15 = 0A 0A 00 02   (src 10.10.0.2)
  beat 2: b16..19 = 0A 0A 00 01 (dst 10.10.0.1) ; b20..23 = B7 99 B7 99 (47001)
  beat 3: b24..25 = 00 3C (UDP len 60 = 80-20) ; b28..31 = "GPP2"
  beat 4: b32..35 = 00 02 03 01 (flags=0, dir=2, kind=3, ver=1)

A normal UDP send of the frozen 52-byte ACK payload to 10.10.0.1:47001 from
source 10.10.0.2:47001 produces exactly that datagram, because the OS fills in
the IP/UDP headers and PC2's permanent neighbour entry points 10.10.0.1 at the
relay board's MAC (02:00:00:00:0B:01), so the frame enters the board instead of
going straight to PC1.

Usage (run on PC2, the machine with 10.10.0.2)
----------------------------------------------
  python send_ack.py --vectors <frozen test_vectors dir> --case BWD_100B
  python send_ack.py --vectors ... --case BWD_100B --kind META --repeat 3
"""
from __future__ import annotations

import argparse
import socket
import time
from pathlib import Path


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--vectors", type=Path, required=True,
                    help="frozen .../j0/test_vectors directory")
    ap.add_argument("--case", default="BWD_100B")
    ap.add_argument("--kind", default="META", choices=["META", "DATA"],
                    help="META -> ACK_META.bin, DATA -> ACK_0000.bin")
    ap.add_argument("--self-ip", default="10.10.0.2")
    ap.add_argument("--dst-ip", default="10.10.0.1")
    ap.add_argument("--port", type=int, default=47001)
    ap.add_argument("--repeat", type=int, default=1)
    ap.add_argument("--gap-s", type=float, default=0.2)
    args = ap.parse_args()

    name = "ACK_META.bin" if args.kind == "META" else "ACK_0000.bin"
    path = args.vectors / args.case / name
    if not path.is_file():
        raise SystemExit(f"missing {path}")
    payload = path.read_bytes()
    if len(payload) != 52:
        raise SystemExit(f"{name} is {len(payload)} B; ack_path requires 52 B "
                         f"so the IPv4 datagram is exactly 80 B")

    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind((args.self_ip, args.port))
    for shot in range(1, args.repeat + 1):
        sock.sendto(payload, (args.dst_ip, args.port))
        print(f"ACK_TX shot={shot} bytes={len(payload)} "
              f"{args.self_ip}:{args.port} -> {args.dst_ip}:{args.port}", flush=True)
        if shot < args.repeat:
            time.sleep(args.gap_s)
    sock.close()
    print(f"ACK_TX_DONE im_datagram_bytes={len(payload) + 28}", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
