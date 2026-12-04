---
title: prj14 光段内部记录契约 v1（16 B 定长头 + CRC-32）
version: v1.0
date: 2026-12-03
milestone: M1
state: 冻结（阶段 1 交付物）
owner: A 组 / PC1 构建
scope: 只约束两块 FPGA 之间的光段封装；PC 侧协议不变
---

# prj14 光段内部记录契约 v1

本文件是 M1 构建计划 §4 阶段 1「封装与 CRC 各有独立软件参考」的冻结件。
RTL 侧（阶段 2）与软件侧（`sw/refmodel/record_ref.py`）都以此为准，任何一侧改动都要先改本文件并重出金向量。

## 1. 记录布局

一条记录 = **16 B 定长头** + **负载** + **4 B CRC-32**。

| 偏移 | 字节 | 字段 | 说明 |
| ---: | ---: | --- | --- |
| 0 | 2 | `magic` | 固定 `0xA5C3`，线上字节序为 `C3 A5` |
| 2 | 1 | `version` | 固定 `0x01` |
| 3 | 1 | `type` | 见 §2 类型表 |
| 4 | 4 | `session` | 会话代号；建链后所有记录必须等于当前会话 |
| 8 | 4 | `seq` | DATA 序号 / 控制累计值，见 §2 |
| 12 | 2 | `length` | 负载字节数（0…2048） |
| 14 | 2 | `reserved` | 必须为 `0x0000`，非零即判坏 |
| 16 | `length` | `payload` | 见 §2 |
| 16+`length` | 4 | `crc32` | 覆盖头 + 负载，不含自身；小端 |

- 记录总长 = `20 + length` 字节，**不补齐到 8 的倍数**，靠 64 位流的 `tkeep` 收尾（§4）。
- 头内所有多字节字段一律**小端**。

## 2. 类型表

| `type` | 名称 | 负载 | `seq` 语义 | 长度约束 |
| ---: | --- | --- | --- | --- |
| `0x00` | `DATA` | 一个完整 IPv4 报文字节（原样，不含以太网头/FCS） | DATA 序号，每发一条 +1 | 20…2048 |
| `0x01` | `HELLO` | 8 B 能力字（见下） | 固定 0 | 必须 8 |
| `0x02` | `CREDIT` | 无 | **累计**空槽信用数（不是增量） | 必须 0 |
| `0x03` | `ACK` | 无 | 已发完帧的**累计**数（发完回执） | 必须 0 |
| `0x04` | `BYE` | 无 | 固定 0 | 必须 0 |

`HELLO` 负载 8 B：

| 偏移 | 字节 | 字段 |
| ---: | ---: | --- |
| 0 | 1 | `role`：0 = 角色 A，1 = 角色 B |
| 1 | 1 | `ver_major`（首版 1） |
| 2 | 1 | `ver_minor`（首版 0） |
| 3 | 2 | `config_id`（地址配置标识，见冻结文档 §4） |
| 5 | 3 | `reserved`，必须为 0 |

`config_id` 取地址参数的低 16 位异或折叠，用来在握手时发现「两边烧了不同地址族」这类静默错配。

## 3. 字节序与 64 位拍打包

Aurora 64B/66B 用户数据宽度 64 位。拍内字节按**小端**排：

```
beat = byte0 | byte1<<8 | byte2<<16 | ... | byte7<<56
```

即记录的第 0 字节落在 `data[7:0]`，第 7 字节落在 `data[63:56]`。这与 AXI-Stream 的 `data[7:0]` 为首字节约定一致，便于直接复用 `axis_word_pack` 一类逻辑。

**尾拍映射（冻结）**：记录长度不一定整除 8。末拍只把剩余 `n` 字节放在 `data[8n-1:0]`，`tkeep = (1<<n)-1`，`tlast = 1`，`data[63:8n]` 写 0。
`tkeep` 必须**低位连续**：软件参考模型对非连续 `tkeep` 直接抛错，RTL 侧同样判坏（否则一次错位会被当成合法记录放过去）。

## 4. CRC-32 定义

| 项 | 值 |
| --- | --- |
| 多项式 | `0x04C11DB7`，**反射形** `0xEDB88320` |
| 输入/输出 | 均反射（LSB first） |
| `init` | `0xFFFFFFFF` |
| `xorout` | `0xFFFFFFFF` |
| 覆盖范围 | 16 B 头 + `length` 字节负载；**不含** CRC 字段自身 |
| 写入方式 | 32 位值**小端**写 4 字节 |

这与以太网 FCS 用同一多项式与方向，所以可以用通用 CRC-32 工具核对。

**两路独立实现互证**（阶段 1 放行条件）：

1. `sw/refmodel/record_ref.py:crc32_bitwise()` —— 手写逐位反射算法，不依赖标准库；
2. `sw/refmodel/record_ref.py:crc32_zlib()` —— 调用 `zlib.crc32`。

自检里两者对同一 768 B 输入必须给出同一值，实测 `0xB0C0DF2A`；标准向量 `crc32("123456789")` 实测 `0xCBF43926`（命中公认值）。

## 5. 金向量（实测，2026-12-03）

来源：`py -3 sw/refmodel/record_ref.py --emit-golden sw/refmodel/golden_vectors.json`
文件 SHA-256：`fcaa1e624ece123917f092034af66055fafd6e3f4bb8731d930187eb6a66fdbd`

确定性载荷公式（RTL testbench 与 PC 工具共用）：

```
payload[i] = (i*13 + seq*29 + 0x5A) & 0xFF
```

步长 13 与 256 互质，单字节平移、交换、丢字节都会让整段不匹配。

| 向量 | 类型 | `session` | `seq` | 负载 B | 记录 B | 拍数 | CRC-32 |
| --- | --- | ---: | ---: | ---: | ---: | ---: | --- |
| `G1_data_20B` | DATA | `0x11` | 0 | 20 | 40 | 5 | `0xD522663A` |
| `G2_data_64B` | DATA | `0x22` | 0 | 64 | 84 | 11 | `0x07E027FC` |
| `G3_data_1200B` | DATA | `0x33` | 7 | 1200 | 1220 | 153 | `0xAD2C6960` |
| `G4_data_1472B` | DATA | `0x44` | `0xFFFFFFFF` | 1472 | 1492 | 187 | `0x2E37E7A8` |
| `G5_tail_5B` | DATA | `0x55` | 12345 | 25 | 45 | 6 | `0x9F24947D` |
| `G6_data_2048B` | DATA | `0x66` | 99 | 2048 | 2068 | 259 | `0xF3D7A66B` |
| `G9_hello_A` | HELLO | `0xABCD` | 0 | 8 | 28 | 4 | `0x0B2C904B` |
| `G10_hello_B` | HELLO | `0xABCD` | 0 | 8 | 28 | 4 | `0x4FD439BA` |
| `G11_credit_32` | CREDIT | `0xABCD` | 32 | 0 | 20 | 3 | `0x5A47469E` |
| `G12_ack_1000` | ACK | `0xABCD` | 1000 | 0 | 20 | 3 | `0x1F7AD904` |
| `G13_bye` | BYE | `0xABCD` | 0 | 0 | 20 | 3 | `0x03D4FB15` |
| `G7_a2_1200B` | DATA（IPv4+UDP 1248 B） | `0x77` | 1 | 1248 | 1268 | 159 | `0xC0635F07` |
| `G8_mtu_1472B` | DATA（IPv4+UDP 1520 B） | `0x77` | 2 | 1520 | 1540 | 193 | `0x9E578E63` |
| `crc32_123456789` | — | — | — | — | — | — | `0xCBF43926` |

`G5_tail_5B` 专门覆盖尾拍余数 5（记录 45 B = 5×8+5），`G7/G8` 是 A2 已签收样包的报文形态（UDP 端口 47001、`10.10.0.1 → 10.10.0.2`）。

## 6. 解码判据（RTL 必须逐条实现）

一条记录只要命中下面任意一条就**整条丢弃并计数**，不得发布到出口帧槽：

| # | 判据 | 反例来源 |
| --- | --- | --- |
| D1 | `magic == 0xA5C3` | 对齐错了会先在这里暴露 |
| D2 | `version == 0x01` | 版本不匹配不猜测兼容 |
| D3 | `type` 在 §2 表内 | 未知类型 |
| D4 | `reserved == 0` | 保留字段非零 |
| D5 | `length` 满足该类型的长度约束 | 见 §2 末列 |
| D6 | 记录字节完整收到（不越界、不提前 `tlast`） | 截断 |
| D7 | CRC-32 匹配 | 位翻转 |
| D8 | `session` 等于当前会话 | 旧会话残留 |
| D9 | `tkeep` 低位连续 | 尾拍映射错 |

对应反向判据实测（`--selftest`）：D7 → `CRC mismatch: wire 0x4382AC18 calc 0xAE5D50E1`；D6 → `need 1220 B, have 1219 B`；D9 → `beat 0 tkeep 0x05 is not contiguous`；D5 → `DATA payload 19 B < IPv4 minimum 20 B`。三组「应 FAIL 就 FAIL」成立，判据不是橡皮图章。

## 7. 会话与序号语义

- `session` 由角色 A 在建链时产生（硬件用自由运行计数器取样，仿真由 TB 指定），角色 B 接受它在 `HELLO` 里看到的值。
- 角色 B 发出的 `HELLO` 必须回带**同一个** `session`；两侧 `role`、`ver_major/minor`、`config_id` 互检通过后握手完成。
- 握手完成前不发送 `DATA`；收到 `DATA` 时若尚未握手，按 D8 丢弃并计数。
- `DATA.seq` 从 0 起，每条 +1，回绕按 32 位自然溢出；接收端按序号判缺口，缺口计数进快照。
- `CREDIT.seq` 与 `ACK.seq` 都是**累计值**，允许合并与重发；收到比已记录的更小的累计值视为旧记录，忽略不报错（幂等）。
- 断链：任一侧发 `BYE` 或链路事件触发重建；重建后 `session` 必须变化，旧会话的 `DATA` 一律丢弃。

## 8. 软件参考模型

```text
py -3 sw/refmodel/record_ref.py --selftest
py -3 sw/refmodel/record_ref.py --emit-golden sw/refmodel/golden_vectors.json
```

API 一览（`record_ref.py`）：

| 函数 | 用途 |
| --- | --- |
| `encode(session, seq, payload, rtype)` | 编一条记录 |
| `encode_hello/credit/ack/bye(...)` | 编控制记录 |
| `decode(stream, offset)` | 解一条记录，校验 D1–D7 |
| `pack_words(data)` / `unpack_words(words)` | 64 位拍打包/解包（含尾拍） |
| `make_payload(n, seq)` | 确定性载荷 |
| `make_udp_like_frame(n, seq)` | 构造 A2 样包形态的 IPv4/UDP 报文 |
| `ipv4_header_checksum(hdr)` | RFC 791 头校验和 |

## 9. 变更控制

改本文件的任一字段、CRC 参数、字节序或长度约束，都必须：

1. 版本号 +0.1 并在此处记变更；
2. 重跑 `--selftest`（必须仍 14/14）；
3. 重出 `golden_vectors.json` 并更新本文 §5 的 SHA-256；
4. 同步 RTL 侧常量表（阶段 2 的 `prj14_pkg.vh`）。

## 10. 变更记录

| 日期 | 版本 | 变更 |
| --- | --- | --- |
| 2026-12-03 | v1.0 | 首版冻结：16 B 头、5 类记录、小端字节序、CRC-32 反射形、13 条金向量、9 条解码判据 |
