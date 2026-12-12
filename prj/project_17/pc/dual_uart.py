"""PC1 S0C1 control. Independent RX and scheduling for physical boards B and A."""
import argparse
import concurrent.futures
import json
import math
import queue
import threading
import time
from dataclasses import asdict, dataclass
from pathlib import Path

from s0c1 import Frame, GATES, MAX_WIRE, VERSION, decode, uint

QUERIES = {"PING", "STATUS", "READ_EVENTS"}
QUEUES = {"A": {"SRC", "-"}, "B": {"RELAY", "OUT", "-"}}


class Nack(RuntimeError):
    pass


@dataclass(frozen=True)
class Applied:
    tick: int
    clock_hz: int
    active: bool
    planned_ns: int
    sent_ns: int
    received_ns: int
    applied_ns: int


@dataclass(frozen=True)
class Status:
    active: int
    clock_hz: int
    remaining_ticks: int
    free_slots: int
    free_bytes: int
    peak_slots: int
    ddr_ready: int
    link_ready: int
    error_flags: int


class Journal:
    def __init__(self, path):
        self.path = Path(path)
        self.lock = threading.Lock()

    def write(self, event, port, **fields):
        record = {"time_ns": time.monotonic_ns(), "event": event, "port": port, **fields}
        with self.lock, self.path.open("a", encoding="utf-8") as output:
            output.write(json.dumps(record, separators=(",", ":")) + "\n")


class Port:
    def __init__(self, name, factory, journal):
        self.name = name
        self.serial = factory(name)
        self.journal = journal
        self.pending = {}
        self.lock = threading.Lock()
        self.transaction = threading.Lock()
        self.dead = threading.Event()
        self.reader = threading.Thread(target=self.receive, daemon=True, name=f"RX {name}")
        self.reader.start()

    def receive(self):
        partial = bytearray()
        discard = False
        try:
            while not self.dead.is_set():
                for octet in self.serial.read(1):
                    if discard:
                        discard = octet != 10
                        continue
                    partial.append(octet)
                    if octet != 10:
                        if len(partial) >= MAX_WIRE:
                            partial.clear()
                            discard = True
                            self.journal.write("oversize", self.name)
                        continue
                    wire = bytes(partial)
                    partial.clear()
                    arrival = time.monotonic_ns()
                    try:
                        frame = decode(wire)
                    except ValueError:
                        self.journal.write("invalid", self.name, wire=wire.hex())
                        continue
                    with self.lock:
                        pending = self.pending.get(frame.key)
                        self.journal.write("rx" if pending else "late_or_unsolicited", self.name,
                                           arrival_ns=arrival, wire=wire.decode("ascii"))
                        if pending:
                            pending.put((frame, arrival))
        except (OSError, ValueError) as error:
            self.journal.write("disconnected", self.name, detail=str(error))
        finally:
            self.dead.set()
            with self.lock:
                for pending in self.pending.values():
                    pending.put((None, time.monotonic_ns()))

    def request(self, frame, timeout, planned_ns=0, before_send=None):
        wire = frame.encode()
        replies = queue.Queue()
        delay = (planned_ns - time.monotonic_ns()) / 1e9
        if delay > 0 and self.dead.wait(delay):
            raise ConnectionError(self.name)
        with self.transaction:
            if self.dead.is_set():
                raise ConnectionError(self.name)
            if before_send:
                before_send()
            with self.lock:
                self.pending[frame.key] = replies
            sent = time.monotonic_ns()
            deadline = sent + int(timeout * 1e9)
            received = None
            try:
                if self.serial.write(wire) != len(wire):
                    raise ConnectionError(f"{self.name}: incomplete command")
                self.journal.write("tx", self.name, wire=wire.decode("ascii"),
                                   planned_ns=planned_ns, sent_ns=sent)
                while True:
                    response, arrival = replies.get(timeout=max(0, (deadline-time.monotonic_ns())/1e9))
                    if response is None:
                        raise ConnectionError(self.name)
                    if arrival > deadline:
                        self.journal.write("late_reply", self.name, key=frame.key,
                                           arrival_ns=arrival, verb=response.verb)
                        raise queue.Empty
                    if response.verb == "NACK":
                        raise Nack(response.args)
                    if frame.verb in QUERIES and response.verb == "RESULT":
                        return response.args
                    if response.verb == "RECEIVED" and response.args == "-":
                        if received is None:
                            received = arrival
                    if response.verb == "APPLIED" and received is not None and frame.verb not in QUERIES:
                        tick, hz, active = response.args.split(",")
                        if uint(hz) == 0 or active not in ("0", "1"):
                            raise ValueError("bad APPLIED")
                        return Applied(uint(tick, 64), uint(hz), active == "1",
                                       planned_ns, sent, received, arrival)
            except queue.Empty as error:
                self.journal.write("timeout", self.name, key=frame.key, verb=frame.verb)
                raise TimeoutError(f"{self.name} {frame.key} {frame.verb}") from error
            finally:
                with self.lock:
                    self.pending.pop(frame.key, None)

    def close(self):
        self.dead.set()
        self.serial.close()
        self.reader.join(timeout=1)


def open_serial(name):
    import serial
    return serial.Serial(name, 115200, bytesize=serial.EIGHTBITS, parity=serial.PARITY_NONE,
                         stopbits=serial.STOPBITS_ONE, timeout=0.05, write_timeout=0.2)


class Controller:
    def __init__(self, ports, journal, factory=open_serial, timeout=0.75):
        if len(ports) != 2 or len(set(ports)) != 2:
            raise ValueError("two distinct USB UART ports are required")
        self.ports = []
        self.timeout = timeout
        self.by_board = {}
        self.lock = threading.Lock()
        self.cmd = 0
        self.failed = set()
        self.retired = set()
        self.reserved = set()
        self.workers = {board: concurrent.futures.ThreadPoolExecutor(
            max_workers=1, thread_name_prefix=f"TX {board}") for board in GATES}
        log = Journal(journal)
        try:
            for name in ports:
                self.ports.append(Port(name, factory, log))
        except BaseException:
            self.close()
            raise

    def next_frame(self, board, run, verb, args):
        with self.lock:
            self.cmd += 1
            number = self.cmd
        return Frame(board, GATES[board], run, number, verb, args)

    def connect(self, board_id):
        if board_id in self.by_board:
            return self.by_board[board_id].name
        for port in self.ports:
            if port in self.by_board.values():
                continue
            frame = self.next_frame(board_id, "IDENTIFY", "PING", "-")
            try:
                reply = port.request(frame, self.timeout)
            except (Nack, TimeoutError, ConnectionError):
                continue
            if reply == VERSION:
                self.by_board[board_id] = port
                port.journal.write("identity", port.name, board=board_id, gate=GATES[board_id])
                return port.name
        raise ConnectionError(f"no verified {board_id}/{GATES[board_id]} on the USB UARTs")

    def command(self, board, run, verb, args="-", planned_ns=0):
        port = self.by_board[board]
        changing = verb not in QUERIES | {"CLOSE", "RESET_RUN"}
        def check_run():
            with self.lock:
                if run in self.failed or (board, run) in self.retired:
                    raise RuntimeError(f"inactive run {run}")
        frame = self.next_frame(board, run, verb, args)
        try:
            return port.request(frame, self.timeout, planned_ns, check_run if changing else None)
        except (TimeoutError, OSError, ValueError, Nack):
            if changing:
                with self.lock:
                    self.failed.add(run)
                # Stop both gates independently. A late APPLIED remains in the log
                # and cannot change the outcome of the original command.
                for target, endpoint in self.by_board.items():
                    threading.Thread(target=self.stop_uncertain, args=(endpoint, target, run),
                                     daemon=True).start()
            raise

    def stop_uncertain(self, endpoint, board, run):
        try:
            endpoint.request(self.next_frame(board, run, "CLOSE", "-"), self.timeout)
        except (Nack, TimeoutError, OSError, ValueError) as error:
            endpoint.journal.write("cleanup_failed", endpoint.name, run=run, detail=str(error))

    def arm(self, board, run, transfer_id, data_frames, ipv4_data_bytes, policy):
        if policy not in {"SNF", "E2E"} or min(transfer_id, data_frames, ipv4_data_bytes) < 1:
            raise ValueError("invalid reservation")
        reply = self.command(board, run, "ARM",
                             f"{transfer_id},{data_frames},{ipv4_data_bytes},{policy}")
        with self.lock:
            self.reserved.add((board, run))
        return reply

    def arm_pair(self, run, transfer_id, data_frames, ipv4_data_bytes, policy):
        for board, name in (("A", "SRC"), ("B", "RELAY"), ("B", "OUT")):
            status = self.get_status(board, name, run)
            if (status.active or not status.ddr_ready or not status.link_ready or status.error_flags
                    or status.free_slots < data_frames + 1 or status.free_bytes < ipv4_data_bytes + 1500):
                raise RuntimeError(f"{board}/{name} cannot reserve {data_frames} DATA and META")
        operations = {board: pool.submit(self.arm, board, run, transfer_id, data_frames,
                                         ipv4_data_bytes, policy)
                      for board, pool in self.workers.items()}
        concurrent.futures.wait(operations.values())
        try:
            return {board: future.result() for board, future in operations.items()}
        except BaseException:
            for board, pool in self.workers.items():
                pool.submit(self.reset_run, board, run)
            raise

    def open_gate(self, board, run, duration_ms, scope, planned_ns=0):
        if scope not in {"META", "DATA"} or not 1 <= duration_ms < 1 << 32:
            raise ValueError("invalid window")
        with self.lock:
            if any((target, run) not in self.reserved for target in GATES):
                raise RuntimeError(f"{run}: reservation must be accepted on both boards")
        return self.command(board, run, "OPEN", f"{duration_ms},{scope}", planned_ns)

    def close_gate(self, board, run, planned_ns=0):
        return self.command(board, run, "CLOSE", planned_ns=planned_ns)

    def schedule_window(self, board, run, start_ns, duration_ms, scope):
        return self.workers[board].submit(self.open_gate, board, run, duration_ms, scope, start_ns)

    def get_status(self, board, queue="-", run="STATUS"):
        if queue not in QUEUES[board]:
            raise ValueError("queue does not belong to the requested board")
        return Status(*(uint(field) for field in self.command(board, run, "STATUS", queue).split(",")))

    def reset_run(self, board, run):
        reply = self.command(board, run, "RESET_RUN")
        with self.lock:
            self.reserved.discard((board, run))
            self.retired.add((board, run))
        return reply

    def read_events(self, board, run):
        cursor = 0
        while True:
            reply = self.command(board, run, "READ_EVENTS", str(cursor))
            if reply == "END":
                return
            next_cursor, event, tick, hz, transfer, fragment, name, used, error = reply.split(",")
            next_value = uint(next_cursor)
            if next_value <= cursor:
                raise ValueError("non-increasing event cursor")
            yield {"cursor": next_value, "event": event, "tick": uint(tick, 64), "clock_hz": uint(hz),
                   "transfer_id": uint(transfer), "fragment_id": uint(fragment), "queue": name,
                   "slots_used": uint(used), "error": error}
            cursor = next_value

    def close(self):
        for port in self.ports:
            port.close()
        for worker in self.workers.values():
            worker.shutdown(wait=True, cancel_futures=True)

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.close()


def opening_delta_ns(source, relay):
    """Conservative bounds using the PC1 clock. Board clocks can differ."""
    return relay.sent_ns - source.applied_ns, relay.applied_ns - source.sent_ns


def latency_summary(samples, timeouts=0):
    values = sorted(item.applied_ns - item.sent_ns for item in samples)
    def percentile(percent):
        return values[math.ceil(percent * len(values)) - 1] if values else None
    return {"samples": len(values), "timeouts": timeouts, "p50_ns": percentile(0.5),
            "p95_ns": percentile(0.95), "p99_ns": percentile(0.99),
            "max_ns": values[-1] if values else None}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("config", type=Path)
    parser.add_argument("--log", type=Path, required=True)
    args = parser.parse_args()
    config = json.loads(args.config.read_text(encoding="utf-8"))
    with Controller(config["ports"], args.log, timeout=config.get("timeout_seconds", 0.75)) as ctl:
        for board in GATES:
            name = ctl.connect(board)
            print(json.dumps({"board": board, "port": name, "status": asdict(ctl.get_status(board))}))


if __name__ == "__main__":
    main()
