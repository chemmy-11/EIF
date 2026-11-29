#!/usr/bin/env python3
"""Bounded Npcap capture with capture-loss statistics for A3."""

import argparse
import ctypes as C
import ipaddress
import struct
import sys
import time
from pathlib import Path

from npcap_capture import PcapError, list_devices, load_wpcap, pcap_pkthdr


class Filter(C.Structure):
    _fields_ = [("length", C.c_uint), ("instructions", C.c_void_p)]


class Stats(C.Structure):
    # Match the Windows pcap_stat ABI, including its trailing fields.
    _fields_ = [(name, C.c_uint) for name in (
        "ps_recv", "ps_drop", "ps_ifdrop", "ps_capt", "ps_sent", "ps_netdrop",
    )]


def configure(lib, name, result, *args):
    function = getattr(lib, name)
    function.restype = result
    function.argtypes = args
    return function


def capture(lib, args, device):
    handle = C.c_void_p
    integer = C.c_int
    create = configure(lib, "pcap_create", handle, C.c_char_p, C.c_char_p)
    error = configure(lib, "pcap_geterr", C.c_char_p, handle)
    activate = configure(lib, "pcap_activate", integer, handle)
    nonblock = configure(lib, "pcap_setnonblock", integer, handle, integer, C.c_char_p)
    compile_filter = configure(lib, "pcap_compile", integer, handle, C.POINTER(Filter), C.c_char_p, integer, C.c_uint)
    set_filter = configure(lib, "pcap_setfilter", integer, handle, C.POINTER(Filter))
    free_filter = configure(lib, "pcap_freecode", None, C.POINTER(Filter))
    stats = configure(lib, "pcap_stats", integer, handle, C.POINTER(Stats))
    error_buffer = C.create_string_buffer(256)
    source = create(device.encode("ascii"), error_buffer)
    if not source:
        raise PcapError(error_buffer.value.decode(errors="replace"))
    try:
        for name, value in (("pcap_set_snaplen", 2048), ("pcap_set_timeout", 20),
                            ("pcap_set_buffer_size", 64 * 1024 * 1024)):
            if configure(lib, name, integer, handle, integer)(source, value) != 0:
                raise PcapError(f"{name}: {error(source)!r}")
        rc = activate(source)
        if rc < 0:
            raise PcapError(f"pcap_activate {rc}: {error(source)!r}")
        if rc > 0:
            print(f"PCAP_WARNING activate={rc} {error(source)!r}", flush=True)
        if nonblock(source, 1, error_buffer) != 0:
            raise PcapError(error_buffer.value.decode(errors="replace"))
        program = Filter()
        expression = f"udp src port {args.port} and udp dst port {args.port} and host {args.host_a} and host {args.host_b}"
        if compile_filter(source, C.byref(program), expression.encode("ascii"), 1, 0xFFFFFFFF) != 0:
            raise PcapError(f"pcap_compile: {error(source)!r}")
        try:
            if set_filter(source, C.byref(program)) != 0:
                raise PcapError(f"pcap_setfilter: {error(source)!r}")
        finally:
            free_filter(C.byref(program))

        header = C.POINTER(pcap_pkthdr)()
        data = C.POINTER(C.c_ubyte)()
        limit = time.perf_counter() + args.seconds
        count = 0
        with args.out.open("xb", buffering=1024 * 1024) as out:
            out.write(struct.pack("<IHHIIII", 0xA1B2C3D4, 2, 4, 0, 0, 2048, lib.pcap_datalink(source)))
            out.flush()
            print(f"CAPTURE_BEGIN {device} seconds={args.seconds} out={args.out}", flush=True)
            while time.perf_counter() < limit:
                rc = lib.pcap_next_ex(source, C.byref(header), C.byref(data))
                if rc == 0:
                    time.sleep(0.001)
                    continue
                if rc != 1:
                    raise PcapError(f"pcap_next_ex {rc}: {error(source)!r}")
                pkt = header.contents
                out.write(struct.pack("<IIII", pkt.ts_sec, pkt.ts_usec, pkt.caplen, pkt.len))
                out.write(C.string_at(data, pkt.caplen))
                count += 1
            result = Stats()
            rc = stats(source, C.byref(result))
            print(f"PCAP_STATS: rc={rc} ps_recv={result.ps_recv} ps_drop={result.ps_drop} "
                  f"ps_ifdrop={result.ps_ifdrop}", flush=True)
            if rc != 0:
                raise PcapError(f"pcap_stats: {error(source)!r}")
        print(f"CAPTURE_OK packets={count} out={args.out}", flush=True)
    finally:
        lib.pcap_close(source)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--list", action="store_true")
    parser.add_argument("--iface", help="unique adapter GUID or description substring")
    parser.add_argument("--host-a", type=ipaddress.IPv4Address)
    parser.add_argument("--host-b", type=ipaddress.IPv4Address)
    parser.add_argument("--port", type=int, default=47001)
    parser.add_argument("--seconds", type=float, default=60)
    parser.add_argument("--out", type=Path)
    args = parser.parse_args()
    try:
        lib = load_wpcap()
        version = configure(lib, "pcap_lib_version", C.c_char_p)().decode(errors="replace")
        print(f"PCAP_LIBRARY {version}", flush=True)
        devices = list_devices(lib)
        if args.list:
            for name, description, _ in devices:
                print(f"IFACE {name} | {description}")
            return 0
        if not (args.iface and args.out and args.host_a and args.host_b and args.host_a != args.host_b
                and 0 < args.seconds <= 3600 and 0 < args.port <= 65535):
            parser.error("capture requires interface, output, two distinct hosts, valid port and duration")
        matches = [name for name, desc, _ in devices if args.iface.casefold() in (name + ' ' + desc).casefold()]
        if len(matches) != 1:
            raise PcapError(f"expected one device for {args.iface!r}, found {len(matches)}")
        capture(lib, args, matches[0])
        return 0
    except (OSError, PcapError) as exc:
        print(f"ERROR {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
