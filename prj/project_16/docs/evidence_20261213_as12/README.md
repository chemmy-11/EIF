> **本目录是入库副本**（`prj/project_16/docs/evidence_20261213_as12/`）。
> 按仓库约定 `prj/project_16/out/` 不入库，原始运行日志留盘，见 `RAW_ON_DISK.md`。
> 本目录收录：脚本、报告、结构化结果、逐字节差分、ILA 波形 CSV、comment 全量备份。
> 唯一权威结论见 [EIF #30](https://github.com/chemmy-11/EIF/issues/30) 的整合回填（comment 7665132103）。
# PC1 证据 · 2026-12-13 上午双板上板（A-S1 → A-S2）

对应工单：[EIF #30](https://github.com/chemmy-11/EIF/issues/30) · 固定任务书 commit `0e6086a`
执行端：PC1（物理板 B / 逻辑 A / G1 / prj16）
本目录记录到 **P0 之前的上板就绪段**（`BOARD_READY` 所需证据），后续 A-S1/A-S2 逐用例追加。

## 1. 板卡身份（现场实测，只读）

| 项 | 实测值 | 工单期望 | 结论 |
|---|---|---|---|
| `REGISTER.EFUSE.DNA_PORT` | `40020001011829680590E285` | `40020001011829680590E285` | PASS |
| `REGISTER.DNA`（规范化去前导零） | `40020001011829680590E285` | 同上 | PASS |
| `IDCODE_HEX` | `13919093` | `0x13919093`（#47 记录） | PASS |
| JTAG target | `localhost:3121/xilinx_tcf/Digilent/210512180081` | 本机唯一目标 | PASS（`llength targets == 1`） |

> **交付脚本缺陷（已记录）**：`scripts/program_board.tcl:16-18` 直接把 `REGISTER.DNA` 去 `0x` 后与
> 24 位十六进制串比较，但本板该属性返回**零填充的 128 bit** 形式
> `0x0000000040020001011829680590e285`，去前缀后为 `0000000040020001011829680590E285`，
> **按下发脚本原样执行会误报 "DNA mismatch"**。本次改为「EFUSE.DNA_PORT 精确比较 +
> REGISTER.DNA 规范化后比较」双判，两者均 PASS 才继续。

## 2. 已加载工件（同次构建）

| 文件 | 字节 | SHA-256 | 说明 |
| --- | ---: | --- | --- |
| `out/routed/source_top.bit` | 9,491,261 | `59D491A0550FE71DB0E604A8850CB059DD96AB83549FC5B1AE101594C568D19E` | PL 位流 |
| `out/routed/source_top.ltx` | 98,393 | `9C443BC7D5B7CF49A345A956BBFDB992275DB9DE8E2DE103EE4357C7A332F5FD` | 探针文件 |
| `out/firmware/prj16_s0c1.elf` | 14,076 | `52A4B1AD544ABE7E278F723472F619FA4F7870C7BAE814F6102EAC6060DD6CED` | 应用固件 |

烧录回执：`INFO: [Labtools 27-3164] End of startup status: HIGH`（DONE 拉高）。

> 注：工单写 `fw/prj16_s0c1.elf`，实际位置为 `out/firmware/prj16_s0c1.elf`；`fw/` 下只有 `.c/.S/.ld` 源与 `build_firmware.py`。

## 3. DDR 校准

- MIG：`CAL_ERROR_MSG = No errors detected during calibration.`
- `CALIBRATION_FAIL.STATUS = FALSE`；`RANK0` 的 DQS gate / write leveling / read deskew / W/R sanity 等阶段全部 `PASS`（无器件支持的项 `SKIP`）。
- ILA 交叉验证：`ddr_ila`（`hw_ila_1`）`calibrated` 探针在 1025 个采样中**恒为 1**。
  原始件 `ddr_ila_calibrated_smoke.csv`（129,579 B）。

## 4. 空载数值基线（UART STATUS，115200 8N1）

`S0C1|A|G1|STATUS|2|RESULT|0,156250000,0,128,262144,0,1,1,0|B654398A`

| active | clock_hz | remaining_ticks | free_slots | free_bytes | peak_slots | ddr_ready | link_ready | error_flags |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 0 | 156250000 | 0 | 128 | 262144 | 0 | 1 | 1 | 0 |

判据符合：`ddr_ready=link_ready=1`、`error_flags=0`、门关闭、队列空（`active=0`、`remaining_ticks=0`）。
原始日志 `identify_A_G1_102020185.jsonl`。

## 5. 边界与未测项

- 本目录**只**证明 PC1 端已就绪；板 B/G2 由 PC2 负责，其 `BOARD_READY` 未见之前不签双端就绪。
- `link_ready=1` 表示 Aurora 通道 up。PC2 板**未重新加载 prj17 r3** 时该值仍可能为 1
  （板卡保留上次配置），**不能**据此推断 PC2 已是 r3。须等 PC2 自报 DNA + 工件摘要。
- GE1 本机侧：网卡「以太网」`1 Gbps`、`10.10.0.1/24`、MAC `08-3C-03-A0-26-96`，与 #47 一致。
  静态邻居 `10.10.0.2` / `10.10.0.11` → `02-00-00-00-0A-01`，与 #47 记录一致（非异常）。
- 本段**未发任何业务包**，A-S1 / A-S2 全部用例状态仍为 `NOT_TESTED`。

## 6. 偏差记录

| # | 项 | 下发脚本 | 实际情况 | 处置 |
|---|---|---|---|---|
| D1 | `program_board.tcl` DNA 比较 | 直接比对去前缀串 | 属性为零填充 128 bit | 双寄存器规范化比较，已述于 §1 |
| D2 | `load_firmware.tcl:7` 目标过滤 | `{name =~ "MicroBlaze*"}` | 命中 2 个（MDM + 应用核），`targets -set` 报错 | 改 `{name =~ "MicroBlaze #*"}`，见 `load_firmware_unique.tcl` |
| D3 | `xsct` 退出码 | — | 上述报错时仍返回 `EXIT=0` | 判据改为扫输出文本，不认退出码 |
| D4 | 工单串口速率 | 115200 8N1 | #47 表记 9600（12-10 旧构建口径） | 以 115200 实测为准，PING/STATUS 均通 |

---

# 第二轮：P0 通路调试（10:20–11:00）

本轮目标是把 P0 打通。结论：**正向链路已推进到「中继入口 accept」，但出口侧被拒，P0 未通过。**

## R1 / R4 / R6：中继入口一律拒收

| 轮次 | 时序 | 结果 |
| --- | --- | --- |
| R1 10:32 | 双门 OPEN META 后 ~1 ms 发帧 | A `peak_slots` 0→1；B `peak_slots`=0、`error_flags`=1；无 ACK |
| R4 10:44 | 双门 OPEN 后延迟 1.5 s | 同上（排除 ARM 跨域竞态） |
| R6 10:55 | 同窗口连发两帧 META | 同上；且**第二帧在源端就被挡**（见 D6） |

A 侧发送链已按 AXI 握手（`tvalid && tready`）重建验证：**32 拍 / 252 B，逐字节等于冻结件**，
尾拍 `keep=0xF0`（MS lane）。原始件 `pc1_tx_ila_narrow.csv`、重建脚本 `rebuild_tx.py`。

> 分析教训：首版重建只按 `tvalid` 取拍，把一次 `tready=0` 的背压停拍误算成"多发 8 字节"，
> 得出过错误结论并已当场撤回。**AXI 流必须用握手规则取拍。**

## 根因 D5：`rx_ipv4` 帧间状态不隔离

`rx_ipv4.sv:62-64` 的 `beat`/`good` **只在 `reset` 或 `tlast` 时清零**；`:41-45` 中任一坏拍即 `good<=0`。
Aurora 链路建立瞬间的杂散 valid 会把 `beat` 推离 0、`good` 打成 0，
于是**配置后的第一帧必然被误判**（`length` 取不到，保持 0 ⇒ `actual(252) != length(0)`）。
实测复现：R1/R4/R6 三帧字节全部正确、三次全部被拒。

## 绕过方案（已验证）：未 armed 预热

`relay_logic.sv:140` 的 `reject_base` 在 `!armed_a` 时逐拍跟随 `rejected_a`，故**未 armed 时被拒不会置 fault**。
实测（10:59）：

| 步骤 | 观测 | 结论 |
| --- | --- | --- |
| 预热帧（B 未 ARM） | B `peak_slots`=0、`error_flags`=**0** | 被拒但不置 fault ✓ |
| 正式帧（双板 ARM + 双门 OPEN） | B `peak_slots`=**1** | **中继入口首次 accept** ✓ |

原始件 `warmup.json`、脚本 `as12_warmup.py`。

## 根因 D6：源端 META 只授权一次

`ddr_frame_queue.sv:67-68`：`authorized = armed && matching_transfer && (is_meta ? !seen_meta : ...)`。
同一冻结 META 连发两帧时，**第二帧在源端即被拒、根本不上 L1**（PC2 实测 `rejected_a` 只 +1）。
⇒ 任何"同帧重发"实验都无效。`RESET_RUN` 会在 `flush && idle` 时清 `seen_meta`（`:97-110`），可复位。

## 根因 D7：出口 C 侧首帧被拒 → fault 锁死

正式帧被入口接受后（`committed=retired=1`），出口侧判非法：

| 计数 | 值 | 含义 |
| --- | --- | --- |
| `rejected_a` | 1 | 仅预热帧被 A 入口拒 |
| `committed` / `retired` | 1 / 1 | 正式帧写入 DDR 并读出 |
| `accepted_c` | 0 | 出口未接受 |
| **`rejected_c`** | **1** | **出口判非法** |
| `ack_frames` / `sent_mac` / `gmii_en` | 0 / 0 / 0 | ACK 与 GE1 出口均未发生 |

`fault` 来自 `relay_logic.sv:136,142`：`out_error = faults[2] || rejected_c != 0` ⇒ `faults[7]` ⇒ `g2.fault`。
**与入口无关**，是出口链的次生。
`outlet.sv:13-15` 的 `rx_ipv4` 是 `TARGET=0 / enable=1'b1 / link_up=全局(b&&a&&c)`，与 A 侧同源结构。

> 设计脆弱点：A 侧有 `!armed` 免罚窗口，**C 侧没有**（`rejected_c != 0` 是电平）。
> 因此"预热绕过"对 C 不成立，**必须改 RTL**（在 `link_up` 上升沿复位 `beat/good`，或给 `rejected_c` 加 base 跟踪）。

## 架构发现 D8：真实业务 ACK 由 PC2 主机产生，中继只做反向隧道

`relay_logic.sv:88-95`：`ge_ack` 解析的是**中继 GE1 收到的帧**（PC2 主机发出）→ `return_path ge_c` 从 C 发回
→ 环回进 B → `rx_ipv4 b_receive` → `return_path b_a` → **A** → 源端 `ack_path`。
⇒ **中继不自答 ACK**；本 kit 也**没有 PC2 侧 ACK 发送工具**。
`ack_frames=0` 是必然而非独立缺陷。

A 侧 `ack_path.sv:22,27-36` 要求 ACK 为**恰好 80 B IPv4 整帧**（10 拍 × 8 B、末拍 `keep=0xFF`）：
`45 00 00 50`、src `10.10.0.2`、dst `10.10.0.1`、端口 `47001→47001`、UDP len `0x003C`、`GPP2`、`00 02 03 01`。
载荷即冻结包 `ACK_META.bin` / `ACK_0000.bin`（各 52 B）。发送工具见 `send_ack.py`。

## 硬件侧旁证

- PC1 业务网卡整个会话 `ReceivedUnicastPackets = 0`（发出 6 帧、收到 0）⇒ **板 A 的 GE1 从未向 PC1 发过包**。
- 源端在 `TVALID=1 && TREADY=0` 期间 data/keep/TLAST 保持稳定 ⇒ **S2.3 源端单点成立，不并入整项**。

## 本轮判据

| 项 | 状态 |
| --- | --- |
| **A-S1.1 源端驻留（仅 A 板）** | **PASS（源端半边）** — 见下 |
| A-S2.3 源端单点（背压稳定性） | **PASS（单点）** — 不并入整项 |
| P0（100 B / 32 KiB 通路复测） | **BLOCKED** — 出口 C 侧首帧被拒即锁 fault |
| A-S1 / A-S2 其余 | `NOT_TESTED` |

### A-S1.1 源端驻留 · 实测（11:05，run `AS12_S11_R1`）

不做 A 门任何 OPEN，只 ARM 后注入 META，观察 3 s 驻留窗口：

| check | 结果 |
| --- | --- |
| `write_occupied_a_slot` | true（A/SRC 槽位被占） |
| `occupancy_reached_reserved_frames` | true |
| `no_new_frame_started` | true（`active=0` 全程，零起帧） |
| `no_error_flags` | true |
| `free_slots_never_negative` | true |
| `no_ack_while_gate_closed` | true（未开门，链路无流量） |

`occupancy_samples = [1, 1, 1, 1, 1, 1]`（6 次采样恒定），`peak_slots = 1`。
原始件 `s11_dwell.json`。

> 范围限制：本条**只**证明「写成功 + 占用上升 + 驻留期间源端零起帧」。
> 工单 S1.1 的其余判据（放行后完整读出、PC2 重组 SHA-256、真实 ACK）**未覆盖**，
> 因此**不得据此签 S1.1 整项**。

### 方案甲的设计错误（11:06，已撤回）

一度设想「不做预热，让正式帧成为 C 的首帧」。实测（run `AS12_P0_R8`）：
`peak_slots = 0`、`error_flags = 1` —— 没有预热时帧在 **A 入口**即被拒，**根本到不了 C**。
⇒ 正确序列必须是「预热 A 入口（B 不 ARM）→ RESET_RUN A → ARM 双板 → 正式帧」，
只有这样正式帧才会成为 C 的首帧。原始件 `r8_c_first.json`。

> 本目录不含任何伪造或推断数据；所有结论均可由所列原始件复算。
