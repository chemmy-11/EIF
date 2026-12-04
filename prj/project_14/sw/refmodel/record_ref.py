#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""prj14 内部光段记录软件参考模型（16 B 定长头 + 负载 + CRC-32）。

定位
----
M1 构建计划 §4 阶段 1 的放行条件之一：`封装与 CRC 各有独立软件参考`。
本文件就是这条条件的软件侧实现，与 RTL 无共享代码：

  * CRC-32 用两条互相独立的实现互证：本文件手写逐位反射算法，运行期再与
    标准库 zlib.crc32 对照；两者对同一输入必须给出同一结果。
  * 提供 encode / decode / Aurora 64 位打包解包，供 RTL testbench、
    PC 侧流量工具与上板取证共用同一份字节契约。

字节序约定（冻结件见 docs/contracts/prj14_internal_record_v1.md）
  * CRC-32 字段按小端写入字节流（低字节在前）。
  * 64 位 Aurora 数据拍按小端打包：记录的第 0 字节落在 beat 的 bit[7:0]，
    第 7 字节落在 bit[63:56]；末拍用 tkeep 标出有效字节。
  * 头内多字节字段一律小端。

用法
----
    py -3 record_ref.py --selftest          # 正向 + 3 组反向判据
    py -3 record_ref.py --emit-golden F     # 生成金向量 JSON 到 F
"""

import argparse
import hashlib
import json
import os
import sys
import zlib

# ---------------------------------------------------------------- 常量（冻结）

MAGIC = 0xA5C3          # 线上字节 C3 A5（小端）
VERSION = 0x01
TYPE_DATA = 0x00        # 负载 = 一个完整 IPv4 报文字节；seq = DATA 序号
TYPE_HELLO = 0x01       # 建链握手；seq = 0；负载 8 B 能力字
TYPE_CREDIT = 0x02      # 空槽信用更新；seq = 累计信用数（不是增量）
TYPE_ACK = 0x03         # 发完回执；seq = 已发完帧累计数
TYPE_BYE = 0x04         # 主动断链；seq = 0
TYPE_NAMES = {
    TYPE_DATA: "DATA",
    TYPE_HELLO: "HELLO",
    TYPE_CREDIT: "CREDIT",
    TYPE_ACK: "ACK",
    TYPE_BYE: "BYE",
}

# HELLO 负载：8 B 能力字（小端）
#   [0]    role        (0=角色A, 1=角色B)
#   [1]    ver_major   (首版 = 1)
#   [2]    ver_minor   (首版 = 0)
#   [3:5]  config_id   (地址配置标识，见冻结文档 §地址)
#   [5:8]  reserved    (必须为 0)
HELLO_LEN = 8

# 各类型允许的负载长度上限（RTL 侧同表，防跨实现漂移）
TYPE_MAX_PAYLOAD = {
    TYPE_DATA: 2048,
    TYPE_HELLO: HELLO_LEN,
    TYPE_CREDIT: 0,
    TYPE_ACK: 0,
    TYPE_BYE: 0,
}

HDR_LEN = 16
CRC_LEN = 4
MAX_PAYLOAD = 2048      # 单条记录最大负载字节数（2 KiB 帧槽上限）
MIN_RECORD = HDR_LEN + CRC_LEN          # 空负载控制记录 = 20 B
SLOT_BYTES = 2048
AURORA_WIDTH = 64

RESERVED_VALUE = 0x0000


# ------------------------------------------------------------------ CRC-32

def crc32_bitwise(data: bytes) -> int:
    """逐位反射 CRC-32（poly 0x04C11DB7 反射形 0xEDB88320）。

    init = 0xFFFFFFFF，xorout = 0xFFFFFFFF，输入/输出均反射。
    这与以太网 FCS 用的是同一个多项式与方向，便于用现成向量核对。
    """
    crc = 0xFFFFFFFF
    for byte in data:
        crc ^= byte
        for _ in range(8):
            if crc & 1:
                crc = (crc >> 1) ^ 0xEDB88320
            else:
                crc >>= 1
    return crc ^ 0xFFFFFFFF


def crc32_zlib(data: bytes) -> int:
    """同一算法的标准库实现（第二路，用作交叉校验）。"""
    return zlib.crc32(data) & 0xFFFFFFFF


# -------------------------------------------------------------- 记录编解码

def _le(value: int, width: int) -> bytes:
    return int(value).to_bytes(width, "little")


def _check_len(rtype: int, payload_len: int) -> None:
    """按类型校验负载长度。RTL 侧用同一张表，越界一律拒绝而不是截断。"""
    if not 0 <= payload_len <= MAX_PAYLOAD:
        raise ValueError("payload_len %d out of 0..%d" % (payload_len, MAX_PAYLOAD))
    if rtype == TYPE_DATA:
        # DATA 必须装得下一个 IPv4 报文（最小 20 B 头）
        if payload_len < 20:
            raise ValueError("DATA payload %d B < IPv4 minimum 20 B" % payload_len)
    elif rtype == TYPE_HELLO:
        if payload_len != HELLO_LEN:
            raise ValueError("HELLO payload must be %d B, got %d"
                             % (HELLO_LEN, payload_len))
    else:
        if payload_len != 0:
            raise ValueError("%s record must carry no payload, got %d B"
                             % (TYPE_NAMES[rtype], payload_len))


def build_header(session: int, seq: int, payload_len: int,
                 rtype: int = TYPE_DATA, version: int = VERSION,
                 magic: int = MAGIC, reserved: int = RESERVED_VALUE) -> bytes:
    """按冻结布局拼 16 B 头。字段越界直接抛错，不静默截断。"""
    if not 0 <= magic <= 0xFFFF:
        raise ValueError("magic out of 16-bit range")
    if not 0 <= version <= 0xFF:
        raise ValueError("version out of 8-bit range")
    if rtype not in TYPE_NAMES:
        raise ValueError("type must be DATA(0) or CTRL(1), got %r" % (rtype,))
    if not 0 <= session <= 0xFFFFFFFF:
        raise ValueError("session out of 32-bit range")
    if not 0 <= seq <= 0xFFFFFFFF:
        raise ValueError("seq out of 32-bit range")
    _check_len(rtype, payload_len)
    if not 0 <= reserved <= 0xFFFF:
        raise ValueError("reserved out of 16-bit range")
    return b"".join((
        _le(magic, 2),
        _le(version, 1),
        _le(rtype, 1),
        _le(session, 4),
        _le(seq, 4),
        _le(payload_len, 2),
        _le(reserved, 2),
    ))


def encode(session: int, seq: int, payload: bytes,
           rtype: int = TYPE_DATA) -> bytes:
    """整条记录 = 16 B 头 + 负载 + 4 B CRC-32（覆盖头与负载，不含自身）。"""
    payload = bytes(payload)
    if len(payload) > MAX_PAYLOAD:
        raise ValueError("payload %d B exceeds MAX_PAYLOAD %d"
                         % (len(payload), MAX_PAYLOAD))
    hdr = build_header(session, seq, len(payload), rtype=rtype)
    body = hdr + payload
    return body + _le(crc32_bitwise(body), 4)


def encode_hello(session: int, role: int, config_id: int,
                 ver_major: int = 1, ver_minor: int = 0) -> bytes:
    """建链握手记录。负载 8 B 能力字，seq 固定 0。"""
    if role not in (0, 1):
        raise ValueError("role must be 0 (A) or 1 (B)")
    payload = bytes((
        role & 0xFF,
        ver_major & 0xFF,
        ver_minor & 0xFF,
        config_id & 0xFF,
        (config_id >> 8) & 0xFF,
        0x00, 0x00, 0x00,
    ))
    return encode(session, 0, payload, rtype=TYPE_HELLO)


def encode_credit(session: int, cumulative_credits: int) -> bytes:
    """空槽信用更新。seq 携带累计值（不是增量），空负载。"""
    return encode(session, cumulative_credits, b"", rtype=TYPE_CREDIT)


def encode_ack(session: int, cumulative_frames: int) -> bytes:
    """发完回执。seq 携带已发完帧的累计数，空负载。"""
    return encode(session, cumulative_frames, b"", rtype=TYPE_ACK)


def encode_bye(session: int) -> bytes:
    """主动断链。"""
    return encode(session, 0, b"", rtype=TYPE_BYE)


def decode(stream: bytes, offset: int = 0):
    """解析一条记录。

    返回 (record_dict, next_offset)。
    任何一项不符合冻结契约都抛 ValueError —— 与 RTL 的「不发布出口帧」对应：
    软件侧也不许把坏记录当成好记录放过去。
    """
    if offset + MIN_RECORD > len(stream):
        raise ValueError("stream truncated before minimum record length")
    hdr = stream[offset:offset + HDR_LEN]
    magic = int.from_bytes(hdr[0:2], "little")
    version = hdr[2]
    rtype = hdr[3]
    session = int.from_bytes(hdr[4:8], "little")
    seq = int.from_bytes(hdr[8:12], "little")
    plen = int.from_bytes(hdr[12:14], "little")
    reserved = int.from_bytes(hdr[14:16], "little")

    if magic != MAGIC:
        raise ValueError("bad magic 0x%04X (expect 0x%04X)" % (magic, MAGIC))
    if version != VERSION:
        raise ValueError("unsupported version 0x%02X" % version)
    if rtype not in TYPE_NAMES:
        raise ValueError("unsupported type 0x%02X" % rtype)
    if reserved != RESERVED_VALUE:
        raise ValueError("reserved field not zero: 0x%04X" % reserved)
    _check_len(rtype, plen)

    total = HDR_LEN + plen + CRC_LEN
    if offset + total > len(stream):
        raise ValueError("stream truncated: need %d B, have %d B"
                         % (total, len(stream) - offset))
    payload = stream[offset + HDR_LEN:offset + HDR_LEN + plen]
    crc_wire = int.from_bytes(stream[offset + HDR_LEN + plen:offset + total], "little")
    crc_calc = crc32_bitwise(stream[offset:offset + HDR_LEN + plen])
    if crc_wire != crc_calc:
        raise ValueError("CRC mismatch: wire 0x%08X calc 0x%08X"
                         % (crc_wire, crc_calc))

    rec = {
        "magic": magic,
        "version": version,
        "type": rtype,
        "type_name": TYPE_NAMES[rtype],
        "session": session,
        "seq": seq,
        "length": plen,
        "reserved": reserved,
        "crc32": crc_wire,
        "payload": payload,
    }
    return rec, offset + total


# ------------------------------------------------------ Aurora 64 位打包解包

def pack_words(data: bytes):
    """把字节流打成 64 位拍，返回 [(word, tkeep), ...]。

    小端打包：第 0 字节在 bit[7:0]。末拍不足 8 字节时 tkeep 只置有效位，
    这正是 RTL 侧 tlast/tkeep 的判据（记录长度不必是 8 的倍数）。
    """
    data = bytes(data)
    out = []
    for base in range(0, len(data), 8):
        chunk = data[base:base + 8]
        word = int.from_bytes(chunk + b"\x00" * (8 - len(chunk)), "little")
        keep = (1 << len(chunk)) - 1
        out.append((word, keep))
    return out


def unpack_words(words):
    """pack_words 的逆操作。tkeep 必须低位连续，否则视为流损坏。"""
    buf = bytearray()
    for idx, (word, keep) in enumerate(words):
        if keep == 0:
            raise ValueError("beat %d has tkeep=0" % idx)
        nbytes = keep.bit_length()
        if keep != (1 << nbytes) - 1:
            raise ValueError("beat %d tkeep 0x%02X is not contiguous" % (idx, keep))
        chunk = int(word).to_bytes(8, "little")[:nbytes]
        buf += chunk
    return bytes(buf)


# ------------------------------------------------------------ 确定性载荷

def make_payload(length: int, seq: int) -> bytes:
    """确定性载荷：payload[i] = (i*13 + seq*29 + 0x5A) & 0xFF。

    RTL testbench 与 PC 侧工具用同一公式，任何字节错位都会让整段不匹配
    （步长 13 与 256 互质，单字节平移/交换都会暴露）。
    """
    if not 0 <= length <= MAX_PAYLOAD:
        raise ValueError("length out of range")
    return bytes(((i * 13 + seq * 29 + 0x5A) & 0xFF) for i in range(length))


def make_udp_like_frame(payload_bytes: int, seq: int) -> bytes:
    """构造一个「A2 样包形态」的 IPv4/UDP 报文（14 B 以太网头之外的部分）。

    首版数据面转发的就是 IPv4 报文本体（不含以太网头），
    所以这里返回从 IPv4 版本/IHL 开始的字节：共 20 + 8 + payload_bytes 字节。
    """
    if payload_bytes < 0 or 20 + 8 + payload_bytes > MAX_PAYLOAD:
        raise ValueError("udp frame does not fit in one slot")
    total_len = 20 + 8 + payload_bytes
    udp_payload = make_payload(payload_bytes, seq)
    udp = b"".join((
        _le(47001, 2),          # src port（业务端口，双向同端口）
        _le(47001, 2),          # dst port
        _le(8 + payload_bytes, 2),
        _le(0, 2),              # checksum 由调用方按需计算；首版只校验 IPv4 头
        udp_payload,
    ))
    # IPv4 头：version/IHL, TOS, total_len, id, flags/frag, ttl, proto, csum, src, dst
    ip_hdr = bytearray(20)
    ip_hdr[0] = 0x45
    ip_hdr[1] = 0x00
    ip_hdr[2:4] = _le(total_len, 2)
    ip_hdr[4:6] = _le(seq & 0xFFFF, 2)
    ip_hdr[6:8] = _le(0x4000, 2)      # DF
    ip_hdr[8] = 64
    ip_hdr[9] = 17                     # UDP
    ip_hdr[10:12] = b"\x00\x00"
    ip_hdr[12:16] = bytes([10, 10, 0, 1])
    ip_hdr[16:20] = bytes([10, 10, 0, 2])
    ip_hdr[10:12] = _le(ipv4_header_checksum(ip_hdr), 2)
    return bytes(ip_hdr) + udp


def ipv4_header_checksum(hdr: bytes) -> int:
    """IPv4 头校验和（RFC 791 算法，头内 checksum 字段须先置 0）。"""
    if len(hdr) % 2:
        hdr = hdr + b"\x00"
    total = 0
    for i in range(0, len(hdr), 2):
        total += (hdr[i] << 8) | hdr[i + 1]
    while total >> 16:
        total = (total & 0xFFFF) + (total >> 16)
    return (~total) & 0xFFFF


# ---------------------------------------------------------------- 金向量

def _hex(data: bytes) -> str:
    return data.hex()


def _sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def build_golden():
    """生成金向量集合。每项都带独立复算所需的全部输入。"""
    vectors = {}

    # G0：CRC-32 标准自证向量（RFC 1952 / zlib 通用）
    vectors["crc32_123456789"] = {
        "input_ascii": "123456789",
        "input_hex": b"123456789".hex(),
        "crc32": "0x%08X" % crc32_bitwise(b"123456789"),
        "note": "标准 CRC-32 自证向量；RTL 与软件任一侧算错都会在这里暴露",
    }

    cases = [
        ("G1_data_20B", TYPE_DATA, 20, 0x00000011, 0),
        ("G2_data_64B", TYPE_DATA, 64, 0x00000022, 0),
        ("G3_data_1200B", TYPE_DATA, 1200, 0x00000033, 7),
        ("G4_data_1472B", TYPE_DATA, 1472, 0x00000044, 0xFFFFFFFF),
        ("G5_tail_5B", TYPE_DATA, 25, 0x00000055, 12345),
        ("G6_data_2048B", TYPE_DATA, 2048, 0x00000066, 99),
    ]
    for name, rtype, plen, session, seq in cases:
        payload = make_payload(plen, seq)
        record = encode(session, seq, payload, rtype=rtype)
        words = pack_words(record)
        vectors[name] = {
            "type": TYPE_NAMES[rtype],
            "session": session,
            "seq": seq,
            "payload_len": plen,
            "record_len": len(record),
            "beat_count": len(words),
            "header_hex": _hex(record[:HDR_LEN]),
            "record_sha256": _sha(record),
            "crc32": "0x%08X" % int.from_bytes(record[-4:], "little"),
            "payload_sha256": _sha(payload),
            "words": [{"data": "0x%016X" % w, "keep": "0x%02X" % k} for w, k in words],
        }

    # A2 样包：1200 B UDP 载荷（含 36 B 压测头口径）与 1472 B MTU 边界
    for name, plen, seq in (("G7_a2_1200B", 1200, 1), ("G8_mtu_1472B", 1472, 2)):
        ip = make_udp_like_frame(plen, seq)
        record = encode(0x00000077, seq, ip)
        vectors[name] = {
            "kind": "ipv4_udp_frame_in_record",
            "udp_payload": plen,
            "ip_total_len": len(ip),
            "record_len": len(record),
            "ip_sha256": _sha(ip),
            "record_sha256": _sha(record),
            "crc32": "0x%08X" % int.from_bytes(record[-4:], "little"),
        }

    # 控制记录：每种一条，覆盖空负载与非空负载两种形态
    control = [
        ("G9_hello_A", encode_hello(0x0000ABCD, 0, 0x1400), TYPE_HELLO),
        ("G10_hello_B", encode_hello(0x0000ABCD, 1, 0xBEEF), TYPE_HELLO),
        ("G11_credit_32", encode_credit(0x0000ABCD, 32), TYPE_CREDIT),
        ("G12_ack_1000", encode_ack(0x0000ABCD, 1000), TYPE_ACK),
        ("G13_bye", encode_bye(0x0000ABCD), TYPE_BYE),
    ]
    for name, record, rtype in control:
        rec, _ = decode(record)
        vectors[name] = {
            "type": TYPE_NAMES[rtype],
            "session": rec["session"],
            "seq": rec["seq"],
            "payload_len": rec["length"],
            "record_len": len(record),
            "beat_count": len(pack_words(record)),
            "header_hex": _hex(record[:HDR_LEN]),
            "record_sha256": _sha(record),
            "crc32": "0x%08X" % int.from_bytes(record[-4:], "little"),
            "words": [{"data": "0x%016X" % w, "keep": "0x%02X" % k}
                      for w, k in pack_words(record)],
        }

    return vectors


# ------------------------------------------------------------ 自检 / 反向判据

def selftest() -> int:
    fails = 0

    def check(name, cond, detail=""):
        nonlocal fails
        if cond:
            print("PASS %-42s %s" % (name, detail))
        else:
            fails += 1
            print("FAIL %-42s %s" % (name, detail))

    # 1) 两路 CRC 实现互证
    probe = bytes(range(256)) * 3
    check("crc_bitwise_equals_zlib",
          crc32_bitwise(probe) == crc32_zlib(probe),
          "0x%08X" % crc32_bitwise(probe))
    check("crc_standard_vector",
          crc32_bitwise(b"123456789") == 0xCBF43926,
          "0x%08X" % crc32_bitwise(b"123456789"))

    # 2) 正向：编解码往返 + 64 位打包往返
    payload = make_payload(1200, 7)
    rec = encode(0x11, 7, payload)
    got, nxt = decode(rec)
    check("roundtrip_bytes", got["payload"] == payload and nxt == len(rec),
          "%d B" % len(rec))
    check("roundtrip_words", unpack_words(pack_words(rec)) == rec,
          "%d beats" % len(pack_words(rec)))
    check("roundtrip_crc", got["crc32"] == crc32_bitwise(rec[:-4]))

    # 3) N2：翻转负载中一个字节 -> 必须 CRC 失败
    bad = bytearray(rec)
    bad[HDR_LEN + 500] ^= 0x01
    try:
        decode(bytes(bad))
        check("N2_payload_bitflip", False, "decode accepted corrupt record")
    except ValueError as exc:
        check("N2_payload_bitflip", True, str(exc)[:48])

    # 4) N3a：流被截断 1 字节 -> 必须拒绝
    try:
        decode(rec[:-1])
        check("N3a_truncated", False, "decode accepted truncated record")
    except ValueError as exc:
        check("N3a_truncated", True, str(exc)[:48])

    # 5) N3b：长度字段被改大，但 CRC 未同步 -> 必须拒绝
    bad2 = bytearray(rec)
    bad2[12:14] = _le(1201, 2)
    try:
        decode(bytes(bad2))
        check("N3b_length_field", False, "decode accepted length tamper")
    except ValueError as exc:
        check("N3b_length_field", True, str(exc)[:48])

    # 6) 边界：2048 B 上限必须接受，2049 B 必须拒绝
    ok = encode(1, 1, make_payload(MAX_PAYLOAD, 1))
    decode(ok)
    try:
        encode(1, 1, b"\x00" * (MAX_PAYLOAD + 1))
        check("boundary_max_payload", False, "encoder accepted 2049 B")
    except ValueError:
        check("boundary_max_payload", True, "2048 B ok, 2049 B rejected")

    # 7) tkeep 非连续必须被拒（防止 RTL 尾拍映射写错时软件侧放过）
    try:
        unpack_words([(0, 0b00000101)])
        check("tkeep_contiguous", False, "accepted non-contiguous tkeep")
    except ValueError as exc:
        check("tkeep_contiguous", True, str(exc)[:48])

    # 8) 类型-长度表必须真的生效（DATA 短于 IPv4 头、HELLO 非 8 B 都要拒）
    for label, call in (
        ("type_len_DATA_19B", lambda: encode(1, 1, b"\x00" * 19)),
        ("type_len_HELLO_7B", lambda: encode(1, 0, b"\x00" * 7, rtype=TYPE_HELLO)),
        ("type_len_CREDIT_payload",
         lambda: encode(1, 0, b"\x00" * 4, rtype=TYPE_CREDIT)),
    ):
        try:
            call()
            check(label, False, "accepted illegal type/length pair")
        except ValueError as exc:
            check(label, True, str(exc)[:48])

    # 9) 控制记录往返
    hello = encode_hello(0xABCD, 0, 0x1400)
    rec_h, _ = decode(hello)
    check("hello_roundtrip",
          rec_h["type"] == TYPE_HELLO and rec_h["payload"][:5] ==
          bytes((0, 1, 0, 0x00, 0x14)),
          "%d B" % len(hello))

    print("\nSELFTEST_RESULT: %s (%d failed)" % ("PASS" if fails == 0 else "FAIL", fails))
    return 0 if fails == 0 else 1


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description="prj14 internal record reference model")
    ap.add_argument("--selftest", action="store_true", help="run positive+negative checks")
    ap.add_argument("--emit-golden", metavar="PATH", help="write golden vectors JSON")
    args = ap.parse_args(argv)

    if not args.selftest and not args.emit_golden:
        ap.print_help()
        return 2

    rc = 0
    if args.selftest:
        rc = selftest()

    if args.emit_golden:
        golden = {
            "contract": "prj14_internal_record_v1",
            "magic": "0x%04X" % MAGIC,
            "version": VERSION,
            "header_len": HDR_LEN,
            "crc_len": CRC_LEN,
            "max_payload": MAX_PAYLOAD,
            "aurora_width": AURORA_WIDTH,
            "crc_poly_reversed": "0xEDB88320",
            "crc_init": "0xFFFFFFFF",
            "crc_xorout": "0xFFFFFFFF",
            "byte_order": "little",
            "generator": os.path.basename(__file__),
            "generator_sha256": _sha(open(__file__, "rb").read()),
            "vectors": build_golden(),
        }
        out = os.path.abspath(args.emit_golden)
        os.makedirs(os.path.dirname(out) or ".", exist_ok=True)
        with open(out, "w", encoding="utf-8", newline="\n") as fh:
            json.dump(golden, fh, indent=2, sort_keys=True)
            fh.write("\n")
        print("GOLDEN_WRITTEN %s  sha256=%s"
              % (out, _sha(open(out, "rb").read())))
    return rc


if __name__ == "__main__":
    sys.exit(main())
