# prj15 v2.0 中继板 B — VIO 观测点与计数口径（2026-12-07）

本文件是 issue #24「在各自可比较的时钟域记录 L1 TX/RX、L2 TX/RX、GE1 出口、反向 ACK、
错误／复位以及出口占用峰值或溢出」的落地说明。

> ## ⚠️ 读法（2026-12-07 修正，务必先读这段）
> `probe_inN` = `sts_<域>[N*32 +: 32]`，而 `sts_<域>` 是 Verilog 拼接向量，
> **下标 0 对应拼接的最右项**。所以 probe 编号与本文件最初按"从上往下"列的顺序是**反的**；
> 下表是按 RTL 实际连线（`rtl/relay3_top.v` 的 `.probe_inN(sts_x[N*32 +: 32])` +
> `rtl/relay3_core.v` 的 `assign sts_*`）逐条核对后的最终版。
> 同次构建的 LTX 里 probe 名仍是 `probe_inN`，**以本表为准**。
> 交叉验证方法：`vio_a.probe_in7`（a_tick）应稳定递增；`vio_mac.probe_in9`（m_tick）同理。

## 1. 四个 VIO 与所属时钟域

| VIO | 时钟域 | 时钟来源 | probe 数 |
|---|---|---|---|
| `vio_a` | clk_a | SFPA（X1Y11）Aurora user_clk | 8 × 32 bit |
| `vio_b` | clk_b | SFPB（X1Y9）Aurora user_clk | 8 × 32 bit |
| `vio_c` | clk_c | SFPC（X1Y10）Aurora user_clk | 8 × 32 bit |
| `vio_mac` | clk_mac | GE1 RGMII 恢复时钟 125 MHz | 11 × 32 bit |

> 每个 VIO 只采样本域信号，**不把计数器跨域搬动**（避免为观测引入新的 CDC 路径）。

## 2. probe 位图（按 RTL 实际连线核对）

### vio_a（sts_a）

| probe | 信号 | 含义 |
|---|---|---|
| `probe_in0` | `st_a` | 状态字：[0]channel_up [1]lane_up [2]hard_err [3]soft_err [4]gt_pll_lock |
| `probe_in1` | `b2a_flush_frames` | B→A 通路链路丢失时被 drain 的残留帧 |
| `probe_in2` | `a2b_drop_frames` | A→B 通路因 FIFO 预留不足整帧丢弃 |
| `probe_in3` | `a_tx_bytes` | SFPA TX beat×8 |
| `probe_in4` | `a_tx_frames` | **SFPA TX 帧数**（L1 反向出口） |
| `probe_in5` | `a_rx_bytes` | SFPA RX beat×8 |
| `probe_in6` | `a_rx_frames` | **SFPA RX 帧数**（L1 入口） |
| `probe_in7` | `a_tick` | clk_a 自由计数（时基） |

### vio_b（sts_b）

| probe | 信号 | 含义 |
|---|---|---|
| `probe_in0` | `st_b` | 状态字（同 vio_a 的位定义） |
| `probe_in1` | `a2b_flush_frames` | A→B 通路残留 drain |
| `probe_in2` | `b2a_drop_frames` | B→A 通路整帧丢弃 |
| `probe_in3` | `b_tx_bytes` | SFPB TX beat×8 |
| `probe_in4` | `b_tx_frames` | **SFPB TX 帧数**（L2 发出） |
| `probe_in5` | `b_rx_bytes` | SFPB RX beat×8 |
| `probe_in6` | `b_rx_frames` | **SFPB RX 帧数**（L2 反向收回） |
| `probe_in7` | `b_tick` | clk_b 时基 |

### vio_c（sts_c）

| probe | 信号 | 含义 |
|---|---|---|
| `probe_in0` | `st_c` | 状态字（同上） |
| `probe_in1` | 保留为 0 | C→GE1 残留清空计数由 GE1 域的 `vio_mac.probe_in10` 读取 |
| `probe_in2` | `c2m_drop_frames` | C→GE1 通路整帧丢弃 |
| `probe_in3` | `c_tx_bytes` | SFPC TX beat×8 |
| `probe_in4` | `c_tx_frames` | **SFPC TX 帧数**（L2 反向发出 = 反向 ACK 上线） |
| `probe_in5` | `c_rx_bytes` | SFPC RX beat×8 |
| `probe_in6` | `c_rx_frames` | **SFPC RX 帧数**（L2 回来、即将进 GE1） |
| `probe_in7` | `c_tick_c` | clk_c 时基 |

### vio_mac（sts_mac，11 个 probe）

| probe | 信号 | 含义 |
|---|---|---|
| `probe_in0` | `ge_tx_bytes` | GE1 TX 字节 |
| `probe_in1` | `ge_tx_frames` | **GE1 出口帧数**（L2 → PC2） |
| `probe_in2` | `ack_fwd` | **反向 ACK 转发帧数**（GE1 RX → SFPC TX） |
| `probe_in3` | `ge_drop_space` | 出口 FIFO 预留不足丢弃 |
| `probe_in4` | `ge_drop_struct` | `ipv4_packet_extract` 结构丢弃（VLAN/IPv6/非 IPv4/坏校验和/超长/截断等） |
| `probe_in5` | `ge_drop_dst` | `dst_ip ≠ PEER_IP` 丢弃 |
| `probe_in6` | `ge_rx_bad` | GE1 RX 坏帧（FCS/tuser） |
| `probe_in7` | `ge_rx_bytes` | GE1 RX 字节 |
| `probe_in8` | `ge_rx_frames` | **GE1 RX 总帧数**（含坏帧、含非业务背景） |
| `probe_in9` | `m_tick` | clk_mac 时基 |
| `probe_in10` | `c2m_flush_frames` | C→GE1 读侧清空帧计数 |

## 3. 对账口径（每次试次读前后差值）

| 段 | 读数 | 期望关系 |
|---|---|---|
| L1 入口 | `vio_a.in6` Δ | = 源板 A 实发帧数（同一试次） |
| L1 → L2 | `vio_b.in4` Δ | = L1 入口 Δ（无丢弃时）；丢弃看 `vio_a.in2` |
| L2 → SFPC | `vio_c.in6` Δ | = L2 发出 Δ（外接光纤段自环） |
| SFPC → GE1 | `vio_mac.in1` Δ | = `vio_c.in6` Δ − `vio_c.in2` |
| GE1 反向 ACK | `vio_mac.in2` Δ | = 业务 ACK 帧数（PC2 实发中被接收的） |
| 反向发出 | `vio_c.in4` Δ | = `vio_mac.in2` Δ（无丢弃时） |
| 反向到 L1 | `vio_a.in4` Δ | = `vio_c.in4` Δ（无丢弃时） |
| 沉没帧 | `vio_mac.in5` + `vio_mac.in4` | 分别为"不是给 PC1 的"与"结构不合格" |

- 判据必须用**增量**：计数器是自由运行 32 bit，单次读数会被历史累计污染。
- `*_bytes` 按 beat×8 计（含末拍未用 lane），与 PC 侧 pcap 的字节数**不等价**；
  逐字节对账请用 PC 侧 pcap + IP total_len。
- **溢出/丢弃一律整帧**：`relay3_beat_fifo` 在帧首做整帧预留（深度 1024 beat，
  预留 320/400 beat），不会发半帧；看到 `*_drop_frames` 非 0 表示该段过载，先降档再复测。
- **占用峰值未单独上报**：本版只上报丢弃/溢出计数（issue #24 的"峰值或溢出"取后者）。
  要看实时占用需在下一版加 probe（FIFO 的 `o_peak_level` 已引出，本版 VIO 没有接出这一读数）。

## 4. 板上启用方式

- 位流不含 ELF：本设计**不用 MicroBlaze / DDR / 固件**，烧 `relay3_top.bit` 即工作。
- VIO 通过 JTAG 读取：Vivado Hardware Manager → 打开 `relay3_top.ltx` → 选对应
  `hw_vio_*`（`u_vio_a` / `u_vio_b` / `u_vio_c` / `u_vio_mac`）→ 读 probe_in。
- 链路指示：`led_link`（T23）= 三个 channel_up 同时为 1；`led_loop`（T22）=
  GE1 收发帧计数高位（有流量时闪烁/常亮，不是逐帧闪烁）。
