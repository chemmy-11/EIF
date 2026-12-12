"""Binary S0C1 replay with two emulated USB UART endpoints and timed faults."""
import argparse
import json
from pathlib import Path
import queue
import sys
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "pc"))
from dual_uart import Controller, latency_summary, opening_delta_ns
from s0c1 import Frame, GATES, decode


class EmulatedSerial:
    def __init__(self, board, delay=0):
        self.board = board
        self.read_queue = queue.Queue()
        self.writes = []
        self.delay = delay
        self.connected = True
        self.drop = False
        self.timers = []
        self.local_tick = 500

    def read(self, _):
        try:
            return self.read_queue.get(timeout=0.01)
        except queue.Empty:
            return b""

    def write(self, wire):
        if not self.connected:
            raise OSError("USB device unavailable")
        frame = decode(wire)
        self.writes.append((frame, time.monotonic_ns()))
        if frame.board != self.board:
            self.reply(frame,"NACK","WRONG_BOARD")
        elif frame.verb == "PING":
            self.reply(frame,"RESULT","S0C1")
        elif frame.verb == "STATUS":
            self.reply(frame,"RESULT","0,156250000,0,128,262144,0,1,1,0")
        elif frame.verb == "READ_EVENTS":
            self.reply(frame,"RESULT","END")
        else:
            self.reply(frame,"RECEIVED","-")
            self.local_tick += 1
            if not self.drop:
                args = f"{self.local_tick},156250000,{int(frame.verb == 'OPEN')}"
                if frame.verb == "OPEN" and self.delay:
                    timer = threading.Timer(self.delay,self.reply,args=(frame,"APPLIED",args))
                    self.timers.append(timer)
                    timer.start()
                else:
                    self.reply(frame,"APPLIED",args)
        return len(wire)

    def reply(self, request, verb, args):
        for byte in Frame(*request.key,verb,args).encode():
            self.read_queue.put(bytes([byte]))

    def close(self):
        for timer in self.timers:
            timer.cancel()


def run(log):
    relay = EmulatedSerial("B")
    source = EmulatedSerial("A", delay=0.045)
    ports = {"COM_RELAY_FIRST": relay, "COM_SOURCE_SECOND": source}
    with Controller(list(ports),log,ports.__getitem__,timeout=0.13) as control:
        assert control.connect("A") == "COM_SOURCE_SECOND"
        assert control.connect("B") == "COM_RELAY_FIRST"
        assert control.get_status("B","OUT").free_slots == 128
        plan_run = "OFFLINE_1"
        control.arm_pair(plan_run,4,58,70176,"SNF")
        now = time.monotonic_ns()+50_000_000
        a = control.schedule_window("A",plan_run,now,10,"DATA")
        b = control.schedule_window("B",plan_run,now+3_000_000,10,"DATA")
        reply_b = b.result()
        reply_a = a.result()
        assert reply_b.sent_ns < reply_a.applied_ns and reply_b.applied_ns < reply_a.applied_ns
        assert reply_a.received_ns < reply_a.applied_ns and reply_a.tick == 502
        lo, hi = opening_delta_ns(reply_a,reply_b)
        assert lo <= hi
        for board in GATES:
            assert not control.close_gate(board,plan_run).active
            assert not list(control.read_events(board,plan_run))
            control.reset_run(board,plan_run)
        next_run = "OFFLINE_2"
        control.arm_pair(next_run,4,58,70176,"E2E")
        source.delay = 0.22
        try:
            control.open_gate("A",next_run,10,"META")
        except TimeoutError:
            pass
        else:
            raise AssertionError("late APPLIED did not time out")
        time.sleep(0.25)
        for peer in (source,relay):
            assert any(frame.run == next_run and frame.verb == "CLOSE" for frame,_ in peer.writes)
        try:
            control.open_gate("A",next_run,10,"DATA")
        except RuntimeError:
            pass
        else:
            raise AssertionError("a failed run reopened")
        relay.connected = False
        try:
            control.get_status("B")
        except OSError:
            pass
        else:
            raise AssertionError("disconnected port succeeded")
        assert control.get_status("A").ddr_ready == 1
        rounds = [json.loads(record) for record in log.read_text().splitlines()]
        assert any(event["event"] == "late_or_unsolicited" and "APPLIED" in event["wire"]
                   for event in rounds)
        return {"status":"PASS","checks":["S0C1 CRC and board mapping on swapped ports",
            "SRC/RELAY/OUT reservation", "independent planned sends", "RECEIVED to APPLIED correlation",
            "late application retained without reviving run", "independent fail-closed cleanup",
            "healthy port usable while other UART disconnected"], "delta_ns":[lo,hi],
            "mock_latency":latency_summary([reply_a,reply_b],timeouts=1)}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--log", type=Path, required=True)
    args = parser.parse_args()
    # Each replay uses its own path to preserve the original evidence.
    if args.log.exists():
        raise FileExistsError(args.log)
    print(json.dumps(run(args.log),indent=2))
