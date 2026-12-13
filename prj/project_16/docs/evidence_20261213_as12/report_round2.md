## PC1 第二轮回填 · 2026-12-13 11:10（北京时间）· P0 通路调试与交付件缺陷

按固定任务书 `0e6086a` 继续。**本轮签出 1 项实测（A-S1.1 源端半边）**，P0 仍 `BLOCKED`，
并新增 6 条交付件缺陷（累计 8 条）。全部结论均可由 §6 所列原始件复算。

### 一、已签 / 未签

| 项 | 状态 | 依据 |
| --- | --- | --- |
| **A-S1.1 源端驻留（仅源端半边）** | **PASS** | §2 |
| A-S2.3 背压稳定性（源端单点） | **PASS（单点）** | §3 |
| P0 · BWD_100B 通路复测 | **BLOCKED** | §4 |
| A-S1.1 中继/放行/重组哈希/真实 ACK 半边 | `NOT_TESTED` | — |
| A-S1.2–S1.4 / A-S2.1–S2.5 | `NOT_TESTED` | — |

> A-S1.1 只签源端半边：工单判据含「放行后完整读出、PC2 重组 SHA-256 匹配、PC1 收到真实 ACK」，
> 这三条本轮**未覆盖**，因此**不得据此签 S1.1 整项**。

### 二、A-S1.1 源端驻留实测（run `AS12_S11_R1`，11:05）

不开任何门，仅 `ARM` 后注入 `BWD_100B/META`，3 s 驻留窗口内 6 次采样：

| check | 实测 |
| --- | --- |
| `write_occupied_a_slot` | true |
| `occupancy_reached_reserved_frames` | true |
| `no_new_frame_started` | true（`active=0` 全程） |
| `no_error_flags` | true |
| `free_slots_never_negative` | true |
| `no_ack_while_gate_closed` | true |

`occupancy_samples = [1,1,1,1,1,1]`（恒定）、`peak_slots = 1`。
判据：写成功 + 占用上升 + **驻留期间源端零起帧**（`g1.sv:42-44` 的 `launch` 依赖 `remaining != 0`，门未开则不成立）。

### 三、A-S2.3 源端单点（背压保持）

源端 ILA 在 252 B 报文发送期间抓到一次真实背压：
采样 `s=488` `a_tx_tvalid=1 && a_tx_tready=0`，该拍**未被传输**，且
`a_tx_tdata/a_tx_tkeep/a_tx_tlast` 在停拍期间保持不变；`s=489` 握手成功后数据前移一拍。
⇒ 工单 S2.3 所要求的「TVALID=1 且 TREADY=0 时数据、TKEEP、TLAST 稳定」**在源端成立**。
**不并入 S2.3 整项**（CLOSE 不截断在途帧、超窗违约等未测）。

### 四、P0 阻塞：链路已切开到「入口 PASS、出口 REJECT」

正向链逐段实测：

| 段 | 观测 | 结论 |
| --- | --- | --- |
| PC1 GE1 → 板 A 入口 | 源端 `peak_slots` 0→1 | PASS |
| 板 A DDR 写读 | `committed/retired = 1/1`（中继侧同） | PASS |
| A → L1 → 中继入口 | 中继 `peak_slots` 0→1（预热后） | PASS |
| L2 → 出口 C | `accepted_c=0`、**`rejected_c=1`**、`sent_mac=0`、`gmii_en=0` | **REJECT** |

`fault` 出处已定量：`relay_logic.sv:136` `out_error = faults[2] || rejected_c != 0`，
`faults[2]=0` 但 `rejected_c=1` ⇒ `:142` `faults[7]` ⇒ `:266` `g2.fault` ⇒ `g2.sv:56` `invalid` ⇒ 后续 `OPEN` 全 `NOT_READY`。
**与入口无关，是出口链次生。**

PC2 侧排除项：`faults[0..5]` 全 0、`ingress_used/out_used=0`、`calibrated=1`、`a/b/c ch_up=1`、
MIG 校准无错。故出口拒绝**不是**溢出/MAC 下溢/链路掉线。

### 五、交付件缺陷清单（累计 8 条）

| # | 文件:行 | 现象 | 影响 |
| --- | --- | --- | --- |
| D1 | `scripts/program_board.tcl:16-18` | 2023.1 的 `REGISTER.DNA` 返回零填充 128 bit，脚本按 24 位串直接比 → 必报 "DNA mismatch" | 两端独立命中，烧录脚本开箱不可用 |
| D2 | `scripts/load_firmware.tcl:7` | `{name =~ "MicroBlaze*"}` 同时命中 MDM 与应用核 → `targets -set` 报 more than one | 同上 |
| D3 | `xsct` 退出码 | D2 报错时仍返回 `EXIT=0` | 判据必须扫文本，不能认退出码 |
| D4 | 工单串口速率 | 工单 115200，`#47` 表记 9600（12-10 旧构建口径） | 需以 115200 为准 |
| **D5** | `rx_ipv4.sv:62-64,41-45` | `beat`/`good` **只在 `reset` 或 `tlast` 清零**；链路建立瞬间的杂散 valid 使**配置后第一帧必然被误判** | 三帧字节全对、三次全被拒（R1/R4/R6） |
| **D6** | `ddr_frame_queue.sv:67-68` | `is_meta ? !seen_meta` ⇒ 同一 META 只能授权一次；重发第二帧在**源端即被拒、不上 L1** | 任何"同帧重发"实验无效 |
| **D7** | `relay_logic.sv:136` + `ddr_frame_queue.sv:143` | `rejected_c != 0` 是电平、无 `!armed` 免罚窗口（对比 `:140` 的 A 侧）；且 `fault` 会连带关闭入口 | **单帧出口失败即需重烧位流**，C 侧无绕过路径 |
| **D8** | 缺件 | 真实业务 ACK 由 **PC2 主机**发出（`relay_logic.sv:88-95` 的 `ge_ack` → `return_path ge_c` → B → A），但 kit 的 `pc/` 只有 `dual_uart.py`/`s0c1.py` | `ack_frames=0` 是必然而非独立缺陷 |

#### D5/D6 的绕过方案（已验证，但**是绕过不是修复**）

`relay_logic.sv:140` 的 `reject_base` 在 `!armed_a` 时逐拍跟随 `rejected_a`，故**未 armed 时被拒不置 fault**：

| 步骤 | 观测 | 结论 |
| --- | --- | --- |
| 预热帧（B 未 ARM） | 中继 `peak_slots=0`、`error_flags=0` | 被拒但不置 fault ✓ |
| 正式帧（双板 ARM + 双门 OPEN） | 中继 `peak_slots=1` | **入口首次 accept** ✓（R1/R4/R6 全为 0） |

⇒ 可用的工作序列：**预热一帧（B 不 ARM）→ `RESET_RUN` A → ARM 双板 → 正式帧**。
正式记录必须写明这是绕过 `rx_ipv4` 无帧首同步的工程手段，**不是修复**；
根治需在 `rx_ipv4` 的 `link_up` 上升沿复位 `beat/good`。

### 六、ACK 通路（架构澄清）

- 中继板**不自答** ACK：`relay_logic.sv:88` 的 `ge_ack` 解析中继 GE1 收到的帧（PC2 主机发出）→ `return_path ge_c` 从 C 发回 → 环回进 B → A → 源端 `ack_path`。
- A 侧 `ack_path.sv:22,27-36` 要求 ACK 为**恰好 80 B IPv4 整帧**（10 拍 × 8 B、末拍 `keep=0xFF`）：
  `45 00 00 50`、src `10.10.0.2`、dst `10.10.0.1`、端口 `47001→47001`、UDP len `0x003C`、`GPP2`、`00 02 03 01`。
- 载荷即冻结包 `ACK_META.bin` / `ACK_0000.bin`（各 52 B，48 B 头 + CRC32）：
  ```
  ACK_META.bin: 47505032010302004a305f545249414c5f564543544f5253000000010000000000000009ffffffff00000001000000008addc989
  ACK_0000.bin: 47505032010302004a305f545249414c5f564543544f52530000000100000000000000090000000000000001000000000ef7f019
  ```
- 硬件旁证：PC1 业务网卡整个会话 `ReceivedUnicastPackets = 0`（发 6 帧、收 0）⇒ **板 A 的 GE1 从未向 PC1 发过包**。

### 七、缺口与恢复条件

| 缺口 | 恢复条件 | 负责人 |
| --- | --- | --- |
| C 出口为何拒 | 重烧清 fault → `l2_ila` 臂于 `c_rx_tlast` → 预热 A 入口 → ARM 双板 → 正式帧，抓 C 侧 32 拍与 `c_ch_up` 序列 | PC1 发帧 / PC2 判读 |
| 若 C 侧字节合法仍拒 | 需改 `rx_ipv4`（`link_up` 上升沿复位 `beat/good`），双方各重出位流 | PC1 / PC2 |
| 若 C 侧字节非法 | 改点在 `g2.sv:62-63` 尾拍 shift 或 `outlet.sv:13` 参数 | PC2 |
| 真实 ACK | PC2 主机实现 52 B ACK 发送（格式见 §6），PC1 侧 `ack_path` 已就绪 | PC2 |

### 八、原件索引

- PC1：`prj/project_16/out/evidence_20261213_as12/`（24 件 + `SHA256SUMS.txt`）
  含 `s11_dwell.json`、`warmup.json`、`r8_c_first.json`、`pc1_tx_ila_narrow.csv`、`rebuild_tx.py`、`send_ack.py`
- PC2：`prj/project_17/out/evidence_20261213_as12/`（54 件）

> 本轮未签 A-S3；P0 与 A-S1/A-S2 其余项均未通过。缺陷 D5–D8 属交付件本身的配对问题，
> 建议单列跟踪，不与用例判定混签。
