## C 侧出口结论 · 2026-12-13 11:15 · 字节层已排除，指向状态层（含一条未测限定）

接 [第二轮回填 7664912835](https://github.com/chemmy-11/EIF/issues/30#issuecomment-7664912835)。
本轮把「出口 C 侧为何拒」从推断推进到字节证据，但**未能定性到单一根因**，因此仍记 `BLOCKED`。

### 一、实验条件（run `AS12_P0_R9`，11:11）

四步序列（这是本轮确立的正确工作序列）：

| 步 | 动作 | 结果 |
| --- | --- | --- |
| 1 | 预热帧，中继 **不 ARM** | 中继 `peak_slots=0`、`error_flags=0` ⇒ 被拒但不置 fault |
| 2 | `RESET_RUN` **仅源板** | Applied（tick 502229260364） |
| 3 | ARM 双板 + 双门 `OPEN META` | 均 APPLIED（源 502332028560 / 中继 29026465476） |
| 4 | 正式帧 11:11:38 | **中继 `peak_slots=1`** ⇒ 入口 accept；该帧成为 **C 侧第 1 帧** |

> 注意：不做第 1 步时，正式帧会停在**入口**（run `AS12_P0_R8` 实测 `peak_slots=0`），根本到不了 C。
> 「不做预热让正式帧成为 C 首帧」的设想是错的，已撤回。

### 二、双向字节对拍（PC1 独立复算，非转述）

| 项 | 源端 A（opt_tx ILA，按 `tvalid&&tready` 重建） | 中继 C（`c_rx_tdata` 32 拍） |
| --- | --- | --- |
| 帧长 | 252 B / 32 拍 | 252 B / 32 拍 |
| `ip_total_length` | 252 | 252 |
| GPP2 magic | `GPP2` | `GPP2` |
| kind/dir/flags (byte33..35) | `01 02 00`（META/BWD/0） | `01 02 00` |
| 严格逐字节 | — | **仅 2 处不同**：off 5 IP ID 低字节 `0x52→0x5A`、off 11 IP 校验和低字节 `0x88→0x80` |

屏蔽「IP ID 与随之变化的 IP 校验和」后：**252/252 字节完全相同**。

⇒ **C 侧收到的数据字与源端发出的完全一致，字节/封装层已排除。**

### 三、必须记录的未测限定

**`l2_ila` 没有 `c_rx_tkeep` 探针**，故上表的 keep 序列**不是实测值**。而 `rx_ipv4` 的
`actual = {beat,3'd0} + nbytes(keep)`，若 C 侧尾拍 `keep` 由 `0xF0` 变为 `0xFF`，
则 `nbytes=8`、`actual = 31*8+8 = 256 ≠ 252` ⇒ `finish_ok=0`，与解析器状态无关。

因此现存**两个候选**，均未被证据排除：

| 候选 | 内容 | 若成立的最小改点 |
| --- | --- | --- |
| (a) 状态层 | `rx_ipv4` 的 `beat`/`good` 帧间不隔离，C 侧首帧 `length`/`good` 取到旧值 | `rx_ipv4.sv`：`link_up` 上升沿或帧首 SOP 复位 `beat<=0; good<=1` |
| (b) keep 层 | 尾拍 keep 在 L2→C 段变成整拍 `0xFF` | `g2.sv:62-63` 尾拍 shift，或 Aurora/L2 尾拍传递 |

旁证倾向 (a)：`g1.sv:57-58` 与 `g2.sv:62-63` 逐字相同，若 keep 会坏则是更大的链路缺陷。
但**在拿到 keep 之前 (b) 不能排除**，记录不得只留一个解释。

> 排除 (b) 的两条路径：① 重出位流给 `l2_ila` 加一根 `c_rx_tkeep`；
> ② 换用帧长为 8 整数倍的对齐向量使 `actual==length` 对 keep 不敏感（需改动冻结向量，须授权）。

### 四、已排除项

| 项 | 依据 |
| --- | --- |
| 出口溢出 / MAC 下溢 / ACK 队列溢出 | `faults[0..5]` 全 0（中继侧实测） |
| 链路掉线 | 32 拍窗口内 `c_ch_up ≡ 1`、`c_lane_up ≡ 1` |
| `enable` | `outlet.sv:13` 为常量 `1'b1` |
| `link_up` 被三路 AND 拉低 | **更正**：`relay_logic.sv:78` 出口绑的是 **`link_c` 单路**；三路 AND（`:75`）只喂 g2，未进 outlet。故不存在被 A/B 抖动拉低的通路 |

### 五、fault 传导链（定量）

`rejected_c = 1` → `relay_logic.sv:136` `out_error = faults[2] || rejected_c != 0` = 1
→ `:142` `faults[7]` = 1 → `:266` `g2.fault` → `g2.sv:56` `invalid` → 后续 `OPEN` 全部 `NOT_READY`。

`ddr_frame_queue.sv:143` 显示 `fault` 同时关闭中继入口写路径 ⇒ **单帧出口失败即需重烧位流**，UART 侧无解。

### 六、本轮判据（不变）

| 项 | 状态 |
| --- | --- |
| A-S1.1 源端驻留（仅源端半边） | **PASS** |
| A-S2.3 背压稳定（源端单点） | **PASS（单点）** |
| P0 | **BLOCKED** |
| A-S1.1 中继/放行/重组哈希/真实 ACK 半边 | `NOT_TESTED` |
| A-S1.2–S1.4 / A-S2.1–S2.5 | `NOT_TESTED` |

### 七、恢复条件

1. 决定候选 (a) 还是 (b)：加 `c_rx_tkeep` 探针重出位流，或换对齐向量做对照测。
2. 若为 (a)：改 `rx_ipv4.sv` 帧首复位；若为 (b)：改 `g2.sv:62-63` 尾拍 shift。
3. 修好后重跑本四步序列，C 侧应 `accepted_c=1`、`sent_mac=1`、GE1 出包。
4. ACK 阶段：`accepted_c=1` 之后由 PC2 主机发 52 B ACK（`send_ack.py` 已就绪并自验 CRC），
   A 侧 `ack_path` 要求恰好 80 B 整帧，PC1 网卡应出现收包。

### 八、原件索引

- PC1：`prj/project_16/out/evidence_20261213_as12/`（26 件 + `SHA256SUMS.txt`）
  新增 `warmup_r9.json`、`warmup_r9_journal.jsonl`、`compare_c_vs_a.py`、`pc2_c_side_beats.txt`
- PC2：`prj/project_17/out/evidence_20261213_as12/`（54 件）

> 本单不签 P0 / A-S1 / A-S2 任何整项。缺陷 D5（`rx_ipv4` 帧间状态不隔离）、
> D7（`rejected_c` 电平无免罚窗口）已在两个实例上复核，建议单列跟踪。
