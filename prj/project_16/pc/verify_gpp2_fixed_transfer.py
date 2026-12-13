"""Verify the released host entry points over UDP loopback with a closed DATA path."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
import json
from pathlib import Path
import socket
import sys
import time

from gpp2_fixed_transfer import (
    VECTOR_COMMIT, load_vector, receive_vector, send_vector, sha256,
)


def loopback_socket():
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 1 << 20)
    sock.bind(("127.0.0.1", 0))
    sock.settimeout(3)
    return sock


def journal(path, records):
    def write(event, **fields):
        records.append(dict(event=event, mono_ns=time.monotonic_ns(), **fields))
        entry = records[-1]
        with path.open("a", encoding="utf-8") as f:
            f.write(json.dumps(entry) + "\n")
    return write


def closed_path(vector, folder, hold_s):
    """Forward META/ACK, park DATA until the entire transfer has arrived, then open."""
    folder.mkdir()
    src_events, dst_events, relay_events = [], [], []
    src_log = journal(folder / "pc1.jsonl", src_events)
    dst_log = journal(folder / "pc2.jsonl", dst_events)
    relay_log = journal(folder / "closed_path.jsonl", relay_events)

    with (closing(loopback_socket()) as src, closing(loopback_socket()) as dst,
          closing(loopback_socket()) as relay, ThreadPoolExecutor(2) as pool):
        start = pool.submit(send_vector, src, relay.getsockname(), vector, src_log,
                            meta_timeout=2, data_timeout=3)
        receive = pool.submit(receive_vector, dst, relay.getsockname(), vector, dst_log, timeout=5)

        raw, addr = relay.recvfrom(65535)
        assert addr == src.getsockname() and raw == vector.meta
        relay_log("forward_meta", sha256=sha256(raw))
        relay.sendto(raw, dst.getsockname())
        ack, addr = relay.recvfrom(65535)
        assert addr == dst.getsockname() and ack == vector.meta_ack
        relay_log("forward_real_meta_ack", sha256=sha256(ack))
        relay.sendto(ack, src.getsockname())

        parked = {}
        by_data = {raw: idx for idx, raw in enumerate(vector.data)}
        for _ in vector.data:
            raw, addr = relay.recvfrom(65535)
            assert addr == src.getsockname(), "receiver sent before DATA release"
            i = by_data[raw]
            assert i not in parked, f"duplicate before release: {i}"
            parked[i] = raw
            relay_log("park_data", index=i, sha256=sha256(raw))
        assert sorted(parked) == list(range(len(vector.data)))
        assert not any(e["event"] == "rx_data_valid" for e in dst_events)
        relay_log("all_parked", count=len(parked), data_to_pc2=0, data_ack_to_pc1=0)

        # During the authorized wait the receiver cannot see DATA and the sender
        # must not retry. A socket timeout also checks for unexpected traffic.
        relay.settimeout(hold_s)
        try:
            relay.recvfrom(65535)
        except TimeoutError:
            pass
        else:
            raise AssertionError("unexpected packet while the DATA path was closed")
        relay.settimeout(3)
        relay_log("open_data")

        # Include one CRC error and a repeated valid fragment before completion.
        bad = bytearray(parked[0])
        bad[-1] ^= 1
        relay.sendto(bad, dst.getsockname())
        for i in (0, 0, *range(1, len(vector.data))):
            relay.sendto(parked[i], dst.getsockname())
            ack, addr = relay.recvfrom(65535)
            assert addr == dst.getsockname() and ack == vector.data_acks[i]
            relay.sendto(ack, src.getsockname())
            relay_log("forward_data_ack", index=i, sha256=sha256(ack))

        sender, receiver = start.result(), receive.result()

    sent_data = [e for e in src_events if e["event"] == "tx_data"]
    assert [e["index"] for e in sent_data] == list(range(len(vector.data)))
    src_meta_ns = next(e["mono_ns"] for e in src_events if e["event"] == "rx_meta_ack")
    dst_meta_ns = next(e["mono_ns"] for e in dst_events if e["event"] == "rx_meta_valid")
    real_meta_ack_ns = next(e["mono_ns"] for e in relay_events if e["event"] == "forward_real_meta_ack")
    dst_first_ack_ns = next(e["mono_ns"] for e in dst_events if e["event"] == "tx_data_ack")
    relay_open_ns = next(e["mono_ns"] for e in relay_events if e["event"] == "open_data")
    all_parked_ns = next(e["mono_ns"] for e in relay_events if e["event"] == "all_parked")
    assert dst_meta_ns <= real_meta_ack_ns <= src_meta_ns < sent_data[0]["mono_ns"]
    assert sent_data[-1]["mono_ns"] < relay_open_ns <= dst_first_ack_ns
    assert any(e["event"] == "rx_ignored" and "CRC" in e["reason"] for e in dst_events)
    assert receiver["duplicates"] == 1 and receiver["payload_sha256"] == vector.expected_sha
    return dict(status="PASS", sender=sender, receiver=receiver, first_data_ack_after_final_send=True,
                submitted_before_first_data_ack=len(parked),
                hold_actual_ms=(relay_open_ns - all_parked_ns) / 1e6)


def failure_case(vector, folder, send_meta_ack):
    folder.mkdir()
    events = []
    writer = journal(folder / "pc1.jsonl", events)
    with (closing(loopback_socket()) as src, closing(loopback_socket()) as peer,
          ThreadPoolExecutor(1) as pool):
        sent = pool.submit(send_vector, src, peer.getsockname(), vector, writer,
                           meta_timeout=0.35, data_timeout=0.35)
        raw, address = peer.recvfrom(65535)
        assert raw == vector.meta and address == src.getsockname()
        if send_meta_ack:
            peer.sendto(vector.meta_ack, address)
            for expected in vector.data:
                raw, from_address = peer.recvfrom(65535)
                assert from_address == address and raw == expected
        else:
            # A valid ACK blob from the wrong UDP peer, then a bad CRC from the correct peer.
            with closing(loopback_socket()) as wrong_peer:
                wrong_peer.sendto(vector.meta_ack, address)
            peer.sendto(vector.meta_ack[:-1] + bytes([vector.meta_ack[-1] ^ 1]), address)
        try:
            sent.result(timeout=3)
        except TimeoutError as exc:
            reason = str(exc)
            assert reason.startswith("DATA ACKs missing:" if send_meta_ack else "META ACK absent")
        else:
            raise AssertionError("a missing ACK unexpectedly completed the sender")
        peer.settimeout(0.05)
        try:
            peer.recvfrom(65535)
        except TimeoutError:
            pass
        else:
            raise AssertionError("sender emitted additional or repeated datagrams")
    count = sum(e["event"] == "tx_data" for e in events)
    assert count == (len(vector.data) if send_meta_ack else 0)
    assert not any(e["event"] == "tx_complete" for e in events)
    return dict(status="PASS", data_sent=count, retries=0, expected_failure=reason)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--vectors", type=Path, required=True)
    ap.add_argument("--out", type=Path, required=True, help="new evidence directory")
    args = ap.parse_args()
    vector = load_vector(args.vectors, "BWD_64KiB")
    assert vector.arm == (4, 58, 70176)
    args.out.mkdir(parents=True, exist_ok=False)
    summary = dict(
        vector_commit=VECTOR_COMMIT, arm=vector.arm, minimum_slots=len(vector.data) + 1,
        scope="UDP loopback, independent receiver, controlled DATA forwarding",
        python=sys.version.split()[0],
    )
    for attempt, hold_s in enumerate((0.12, 0.24, 0.50), 1):
        summary[f"closed_path_{attempt}"] = closed_path(vector, args.out / f"closed_path_{attempt}", hold_s)
    summary["missing_valid_meta_ack"] = failure_case(vector, args.out / "missing_valid_meta_ack", False)
    summary["missing_data_acks"] = failure_case(vector, args.out / "missing_data_acks", True)
    summary["status"] = "PASS"
    (args.out / "RESULT.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(summary))


if __name__ == "__main__":
    main()
