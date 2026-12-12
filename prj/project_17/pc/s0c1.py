"""S0C1 wire format pinned to GSnFPipe-FPGA-PP e8c38b481271."""
import re
import zlib
from dataclasses import dataclass

VERSION = "S0C1"
GATES = {"A": "G1", "B": "G2"}
RUN = re.compile(r"[A-Za-z0-9_-]{1,16}")
DEC = re.compile(r"(?:0|[1-9][0-9]*)")
CRC = re.compile(rb"[0-9A-F]{8}")
MAX_WIRE = 256


def uint(value, bits=32):
    if not isinstance(value, str) or DEC.fullmatch(value) is None or len(value) > 20:
        raise ValueError("invalid unsigned decimal")
    number = int(value)
    if number >= 1 << bits:
        raise ValueError("unsigned decimal overflow")
    return number


@dataclass(frozen=True)
class Frame:
    board: str
    gate: str
    run: str
    cmd: int
    verb: str
    args: str

    @property
    def key(self):
        return self.board, self.gate, self.run, self.cmd

    def encode(self):
        body = "|".join((VERSION, self.board, self.gate, self.run,
                         str(self.cmd), self.verb, self.args)).encode("ascii")
        wire = body + f"|{zlib.crc32(body):08X}\n".encode("ascii")
        if decode(wire) != self:
            raise ValueError("invalid field")
        return wire


def decode(wire):
    if not 1 <= len(wire) <= MAX_WIRE or not wire.endswith(b"\n"):
        raise ValueError("invalid frame length or delimiter")
    body, sep, crc = wire[:-1].rpartition(b"|")
    if not sep or not CRC.fullmatch(crc) or int(crc, 16) != zlib.crc32(body):
        raise ValueError("invalid CRC")
    version, board, gate, run, cmd, verb, args = body.decode("ascii").split("|")
    number = uint(cmd)
    if (version != VERSION or GATES.get(board) != gate or not number
            or not RUN.fullmatch(run) or not re.fullmatch(r"[A-Z_]+", verb)
            or not args or any(not 33 <= ord(c) <= 126 for c in args)):
        raise ValueError("invalid field")
    return Frame(board, gate, run, number, verb, args)
