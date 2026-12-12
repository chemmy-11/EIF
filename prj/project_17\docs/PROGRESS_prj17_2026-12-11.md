# prj17 构建进展｜2026-12-11（第 1 轮：开工 → 综合）

> 目标：EIF issue #28（A-S3 构建交付，PC2 侧）。基线：EIF `9dc12146`，S0 `e8c38b48`，
> 向量 `110265b3`。本文件只记**本机实测**，跨机结论不写。

## 1. 环境实测

| 项 | 实测值 | 来源 |
|---|---|---|
| Vivado | 2023.1（SW Build 3865809） | `out/create_project.log` 头 |
| Tcl | 8.5.14 | `probe_ip_gen.log` `TCL_OK 8.5.14` |
| 器件 | `xcku060-ffva1156-2-i` | 同上 |
| Vitis / xsct / mb-gcc | `D:\vavido\Vitis\2023.1\bin\xsct.bat`、`gnu\microblaze\nt\bin\mb-gcc.exe` | 存在性检查 |
| git CLI | **不存在**（`Get-Command git` 失败） | 本机实测 |
| Python | 3.12.10（`py`） | `py -V` |

## 2. 本轮产物

| 产物 | 路径 | 状态 |
|---|---|---|
| prj17 工程 | `vivado/prj17.xpr` | ✅ 建成（`CREATE_PROJECT_TCL_OK`，104 s） |
| 3×Aurora IP | `ip/aurora_64b66b_{0,1,2}`（prj15 板证件 import + generate） | ✅ |
| DDR4 MIG | `ip/ddr4_0`（prj10 板证件 import + `System_Clock No_Buffer`） | ✅ `DDR4_XCI_ADDED` |
| MicroBlaze BD | `prj17.srcs/sources_1/bd/mb_ctrl` | ✅ 验证通过（`validate_bd_design` + `save_bd_design`） |
| 自定义 AXI-Lite 从机 | `rtl/relay17_ctrl_axil.v`（BD 内 module reference） | ✅ 段 `relay17_ctrl_axil_0/s_axi/reg0` @ `0x44A0_0000` |
| UARTLite | 115200 8N1 @ `0x4060_0000` | ✅（S0C1 起点） |
| 约束 | `xdc/relay17_board.xdc`（DDR4 107 脚 + GE1 + UART + 三光口 + 时钟/IO 延迟） | ✅ `xdc_lint`：**不阻断**（109 条全部 known-benign） |
| 自写 RTL | 7 个 `relay17_*.v` | ✅ 单元精化 6/6 通过（`UNIT_ELAB_DONE fails=0`） |
| 综合 | `launch_runs synth_1` | 🔄 后台运行（job `tcljob-20261211-233941-05e5d1`） |

## 3. BD 地址映射（实测）

```text
microblaze_0/Data        LMB BRAM        0x0000_0000  64K
microblaze_0/Instruction LMB BRAM        0x0000_0000  64K
microblaze_0/Data        axi_uartlite_0  0x4060_0000  64K
microblaze_0/Data        relay17_ctrl_axil_0  0x44A0_0000  4K
```
来源：`create_project.log` 的 `Slave segment ... is being assigned` 行 + `BD_CTRL_SEGS`。

## 4. 本轮暴露并修复的问题（带证据）

| # | 现象 | 根因 | 修法 |
|---|---|---|---|
| 1 | `[Synth 8-9315] concurrent assignment to a non-net 'm_axi_arid'` | 同一端口既在 always 里赋值又在 `assign` 驱动 | 改 `output reg` 并删掉 `assign`（`relay17_ddr_rd.v`） |
| 2 | `[Synth 8-2577] procedural assignment to a non-register 'm_axi_arid'` | 上一条修复只改了一半 | 同上，最终确定为 `reg` + always 驱动 |
| 3 | `[Vivado_Tcl 4-393] 'Synthesis' target ... is stale (mb_ctrl.bd)` | BD 产物未生成 | `generate_target all [get_files mb_ctrl.bd]`（已并入 `create_project.tcl` 与 `elab_check.tcl`） |
| 4 | `[Synth 8-11365] xpm_cdc_handshake ... 'src_rst'/'dest_rst'/'src_active' does not exist` | **2023.1 的 xpm_cdc_handshake 无复位/active 端口**（`xpm_cdc.sv:469` 实测端口表） | 删掉这三个连接，改 `INIT_SYNC_FF=1` 保证启动确定（`relay17_snapshot_xfer.v`、`relay17_top.v`） |
| 5 | `[Synth 8-439] module 'aurora_64b66b_0' not found`（`synth_design -rtl`） | **`synth_design -rtl` 不解析 OOC IP**：IP 以 OOC DCP 形式提供，RTL-elab 模式读不到 | 放弃 `synth_design -rtl` 作为全设计快速检查；改为「自写模块单元精化 + 真实 `launch_runs synth_1`」 |

## 5. 设计决策（附依据）

1. **写引擎每个 64 B 字一条 AWLEN=0 突发**：MIG 为 512-bit AXI；prj4 实测 AXI4 跨 4 KB
   边界会错帧（`mig_verify_top.v:59-62`），单拍突发天然不跨页，槽 2 KiB 对齐。
2. **不复用 prj10 的 `axi4_master_bridge.v`**：其吞吐为 **1 B/ui_clk ≈ 300 MB/s**
   （`axi4_master_bridge.v:353-361,639-649`），低于 10GbE 线速 1.25 GB/s；本工程自写
   512-bit 宽度路径。prj10 的**契约结论**（校准前禁止发 AXI、坏响应不覆盖、满槽丢弃）
   全部沿用。
3. **Aurora 走 XCI 复制 + `import_ip`**：本仓不存在 `create_ip -name aurora_64b66b`
   （prj15/prj13 都是 import 板证 XCI），不重造参数。
4. **GE1 IDELAY 取 1150 ps**：prj15 RTL 默认 1250，但出件位流由 `finish_routed.tcl:9`
   统一改写为 1150（板测件）。本工程跟板测件，并在 R1 报告登记。
5. **UART 校准期不可用**：`uart_rxd`(AE33) 与 DDR4 校准字节组共 BITSLICE
   （prj13 实测 `[DRC PDRC-203]`），XDC 已加 `UNAVAILABLE_DURING_CALIBRATION`。

## 6. 下一步（按依赖顺序）

1. 综合结束 → 读 `out/synth_utilization.rpt` / `synth_timing_max.rpt` / `synth_cdc.rpt`，
   修 `[Synth 8-*]` 致命项与未约束路径。
2. 实现 + 出流（`build_impl.tcl`）→ R1 报告集；`report_clocks` 钉住 `ui_clk` 实测频率
   （prj10 文档 300/75 MHz 两说，必须实测）。
3. R2/R3/R4 仿真（MIG 模型 + DDR 模型；冻结向量注入）。
4. MicroBlaze 固件（S0C1 命令集，`fw/`）+ ELF；R5 套件打包与干净目录复验。
5. 回 EIF issue #28：分支/源码 SHA/接口引用/复跑入口 + R1–R5 证据；R6 记 `BLOCKED(无硬件)`。


## 7. 第 1 轮补记：仿真（R2/R3/R4 离线判据）

`sim/tb_relay17.v` + `sim/relay17_sim_top.v` + `sim/relay17_axi_ram.v`（行为级 AXI4
从机替代 MIG），xsim 运行结果：**21 个检查全部 PASS，errors=0**（`out/sim/xsim.log`）。

覆盖项与判据映射：

| 用例 | 判据 | 结果 |
|---|---|---|
| T0 | 复位后 free_slots=128 | PASS |
| T1a–d | 关门有数据：写 DDR、SFPB 不启动、槽占用 +1 | PASS |
| T4a–c | 写响应 SLVERR：不发布描述符、槽归还、计错 | PASS |
| T5a–b | 末窗预算不足：门开着也**不**放行 | PASS |
| T6a–d | 开窗后驻留帧发出、长度/字节逐字节一致、槽回收 | PASS |
| T3a–d | 128 槽填满后第 129 帧被拒（不覆盖）、计数正确、复位清空 | PASS |
| T7a–b | SFPC RX → GE1 TX 出口；同时 DDR 写计数不变（结构隔离） | PASS |
| T8a | GE1 RX 反向帧 → SFPC TX（含真实 FCS 与 IPv4 校验和） | PASS |

**仿真过程中发现并修复的 3 个真实设计缺陷**（都不是测试平台问题）：

1. **门控死锁**：`frame_ready` 原取自"输出 FIFO 非空"，而输出 FIFO 只有拿到
   许可（先要 frame_ready）才会被读引擎填充 → 门永远不启动。
   修法：新增 `desc_avail`（描述符 FIFO 非空）经 `xpm_cdc_single` 从 ui_clk 同步到
   clk_b，作为 `frame_ready`（`rtl/relay17_top.v`、`sim/relay17_sim_top.v`）。
2. **帧首拍丢失**：写引擎在帧首拍用 `have_slot` 判定是否写入累加器，而 `have_slot`
   本拍末才置位 ⇒ 每个 512-bit 字错位、首字节为 X（长度仍正确，极隐蔽）。
   修法：改用组合条件 `acc_we = acc_take && !drop_mode && (have_slot || (frame_first && alloc_ok))`
   （`rtl/relay17_ddr_wr.v`）。
3. **GE1 RX sop 错拍**：`rx_sop <= mac_rx_start` 比首字节晚一拍，`relay3_rx_buf`
   因此丢帧。修法按 prj15 `relay3_core.v:158-165`：用帧内标志
   `rx_sop = mac_rx_valid & ~rx_in_frame`（两个顶层同样修正）。

**R2 尚未闭合的部分（如实记录）**：本仿真用**行为级 AXI RAM**，尚未用 2023.1 生成的
**MIG 仿真模型 + DDR memory model** 跑完整路径（任务书 R2 原文要求）。该项仍待补，
不能算 R2 通过。


## 8. 第 1 轮补记 2：首次后布线（R1 未通过）与根因

`launch_runs impl_1 -to_step write_bitstream` 完成 route，但：

1. `[DRC PDRC-203]` 阻塞 bitgen：`uart_rxd`(AE33) 落在 DDR4 校准字节组 BITSLICE_1。
   → XDC 补 `set_property UNAVAILABLE_DURING_CALIBRATION TRUE [get_ports uart_rxd]`
   （此前只在文档里写了，**没真加进 XDC**，这一轮补上）。
2. **时序未收敛**：`WNS = -0.099 ns`、`WHS = +0.024 ns`（`out/probe_worst_max.rpt`）。
   违例只有 5 条，最差一条是
   `u_ddr4/.../calDone_gated_reg/C -> u_mb_ctrl/.../relay17_ctrl_axil_0/s_axi_rdata_reg[2]/D`
   —— **ui_clk → init_clk 的未同步单 bit 直连**（`calib_done`、三条链路 up 位）。
   由于 ui_clk 是 init_clk 经 MIG MMCM 生成的派生时钟，两条时钟在同一异步组内，
   这条路径会被当作同步路径分析（时钟路径偏斜 -2.771 ns 直接吃掉预算）。
   → 四个状态位全部改走 `xpm_cdc_single`（自带 scoped 约束），控制域改用同步后的值。
3. 其余 4 条违例 ≤0.027 ns：RGMII RX `IDDRE1`（输入预算）与 MIG 内部
   `u_ddr_mc_arb`。处置：
   · RGMII IDELAY 默认值从 1250 ps 改为 **1150 ps**（与 prj15 出件位流一致，
     板证件；prj15 是布线后脚本改写，这里直接改参数让约束在布局布线期生效）；
   · 实现指令改 `PLACE/PHYS_OPT/ROUTE = Explore`，**不放宽任何约束**。

随后用 `scripts/build_all.tcl` 一次跑完 综合→实现→出流→报告（单进程串起，
避免"综合完成但实现跑旧网表"）。结果见下一节。


## 9. 第 1 轮补记 3：R1 首过（build_all2）

`build_all2.log`（TEMP 指向 `D:/fpga/.tmp/vtmp` 后重跑）关键行：

```text
SYNTH_STATUS synth_design Complete!
INFO: [Route 35-416] Intermediate Timing Summary | WNS=0.013  | TNS=0.000  | WHS=0.024  | THS=0.000  |
INFO: [Route 35-20] Post Routing Timing Summary | WNS=0.013  | TNS=0.000  | WHS=0.024  | THS=0.000  |
INFO: [Route 35-61] The design met the timing requirement.
INFO: [Mig 66-...] （无）
write_bitstream completed successfully
IMPL_STATUS write_bitstream Complete!
BIT_OK  out/relay17_top.bit   (12,571,054 B)
LTX_OK  out/relay17_top.ltx   (155,924 B)
TIMING: setup_wns=0.013 hold_whs=0.024
IMPL_OK
```

⇒ **R1 的时序/DRC/util/IO 面已过**（WNS +0.013 / WHS +0.024，TNS/THS=0，失败端点 0；
bitgen 前 DRC 无 Error；报告集已落 `out/impl_*.rpt`，汇总见 `docs/R1_EVIDENCE.md`）。

**环境坑（第 2 轮实证）**：第二次实现的 opt_design 在 `Phase 1 Generate And Synthesize
MIG Cores` 直接失败：

```text
ERROR: [IP_Flow 19-3805] Failed to generate and synthesize debug IP xilinx.com:ip:ddr4_phy:2.2
ERROR: [Mig 66-119] Phy core regeneration & stitching failed ... Temp/8368
ERROR: [Opt 31-306] MIG/Advanced IO Wizard Cores generation Failed
```

与坑 #61 同型（`%TEMP%` 残渣导致 MIG PHY 重建失败）。处置：`build_all.tcl` 开头把
`TEMP/TMP` 指向 `D:/fpga/.tmp/vtmp` 并清空，重跑即过。**长构建脚本必须自带这一步。**

## 10. CDC 分类（R1 唯一遗留）

`report_cdc -details` 明细 212 行，其中 **165 行**源端是
`u_mb_ctrl/.../relay17_ctrl_axil_0/inst/cfg_*`，即 AXI-Lite 配置寄存器（init_clk）
直连到 clk_b / ui_clk 的**准静态会话配置**；其余 47 行在 vendor IP 内（Aurora/MIG）。

处置：`cfg_open_ms/cfg_budget_ticks/cfg_guard_ticks`（96 bit → clk_b）与
`cfg_run_id/cfg_txn_id`（32 bit → ui_clk）改为 `xpm_cdc_array_single`
（XPM 对准静态多 bit 的官方件，报告里从 CDC-1 Critical 转为 CDC-3 Info）。
改完 `xvlog` 语法通过，`build_all3` 重建中；重建后的 CDC 计数以
`docs/R1_EVIDENCE.md` 为准。


## 11. 第 3 轮：R5 套件发布 + R2 的 MIG 模型仿真（未过，暴露真实缺陷）

**R5（套件）PASS**
- `package_kit.ps1` → 28 文件；ZIP 7,239,608 B；SHA-256
  `813b007322f922c5001ee62f845af6a550226dd6b216e811cedff645257f5b04`
- `verify_kit.ps1 -Zip …` → `KIT_CHECKED 28`、`KIT_VERIFY: PASS`
- 同次构建链：bit 12,571,054 B + LTX 155,924 B（build_all3）→ XSA 3,475,756 B（03:14 导出）
  → ELF 70,484 B（03:17，sha256 `2c5b15c1…62b87c6`）
- 已发布：`ljh888666/EIF` Release `prj17-as3-pc2-20261212` 的资产
  `prj17_relay_g2_kit_20261212.zip`（上游只读，故落在 fork）

**R2（MIG 仿真模型 + DDR4 器件模型）未通过，但给出了关键证据**

`sim/tb_mig_path.v` + `scripts/run_mig_sim.tcl`（工程 sim_1 fileset，自动带 MIG 仿真模型）：

```text
PASS  M1 calibration completed          <- 真实 MIG 校准在仿真里跑完
PASS  M3 frame written to DDR
PASS  M4 no BRESP error
PASS  M5 frame read back
M6_DIAG got_len=29 (want 256)           <- 256 B 帧只回来 29 B
FAIL  M6 payload byte-exact
PASS  M7 slot returned
```

⇒ **写/读/槽/校准都对，描述符的字节数在"末字刚好满 512-bit"时算错**。
行为级 AXI RAM 的旧 TB 只测过 1000 B（末字 40 B，非整字），恰好绕过了这一类，
所以在 R2 用真实模型 + 256 B 帧时才暴露。这与坑 #32「数据通路 TB 必须逐字节校验、
且要覆盖帧长对字宽的整余数两类」同型，是我方 TB 覆盖不足。

待修（下一轮）：`relay17_ddr_wr.v` 的 `frame_bytes` 计算——`tail_cnt`/`tail_keep`
在本拍用非阻塞赋值锁存，而同一拍的 `tail_bytes` 组合式仍读旧值（L139-140 / L231 / L283
的相对次序），导致末字为整字时少算。修法：用"本拍组合值"（`acc_cnt`、`s_tkeep`）而不是
寄存后的 `tail_cnt`/`tail_keep` 参与 `frame_bytes`。

**M6 迭代记录（同轮）**：把 TB 驱动改成尊重 `s_tready` 之后，`got_len` 从 29 变成 32
（期望 256）；描述符 bytes 仍只覆盖 4 拍（words_done=0、tail_cnt=3）。说明除 TB 驱动外，
引擎在"每 8 拍离开 S_ACC 去写 DDR"这个节奏上还有丢拍。**未定档（L1 假说）**，
下一轮继续查：先加 `s_tvalid/s_tready` 逐拍计数与 `acc_cnt` 打印，区分"TB 少驱动"还是"引擎漏收"。

**R2 第 4 轮：逐字节失败已收敛到一个具体症状**

```text
M6_DIAG first_mismatch j=0 got=00 want=07 got_len=256
M6_DIAG beats_driven=32 desc_bytes=256 frames_out=1
```

三个数一起看：TB 驱动 32 拍全被收下；引擎算出的描述符 256 字节**正确**；
读回长度也是 256 字节、1 帧带 tlast —— 只有**首个 64-bit 字读回全零**。
⇒ 写引擎与描述符都没问题，问题在"第一个 512-bit 字写入 DDR / 读出"这一小段。

同轮还纠正了我先前的两次误判（都是我方 TB 缺陷，不是 RTL）：
1. TB 驱动不看 `s_tready`（引擎每 8 拍要离开 S_ACC 写 DDR）→ 已改为等待握手；
2. 监控器在 for 循环里用非阻塞自增，8 条 lane 写到同一索引、`got_len` 每拍只加 1
   → 这就是 `got_len=29/32` 的来源，改成阻塞赋值后 `got_len=256`。
   教训与坑 #32 同型：**TB 自身的计数/收集逻辑必须逐字节可核**，否则会把 TB 缺陷
   误判成 RTL 缺陷（本轮先误记为"描述符字节数算错"，实为监控器缺陷）。

下一轮：查 S_WA 第一笔写事务的 `wdata`/`wstrb` 与 `words_done` 的先后（首个 512-bit
字是否在 `have_slot` 生效前发出，或读引擎首拍 `word` 取自未装载寄存器）。

**R2 第 5 轮：写侧与读侧被一对照切开**

```text
WBEAT0 addr=00000000 strb=ffffffffffffffff data_lo=0e0d0c0b0a090807
        -> DDR 地址 0 收到的是 07 08 09 0a 0b 0c 0d 0e，正是 TB 的期望图样；
           strobe 全 1、地址 0、单拍 burst 的 wlast 也发了。
RBEAT0 data_lo=0000000000000000 (want 0807060504030201)
        -> 读回的第一拍全零。
```

⇒ **写通路（引擎 -> AXI -> MIG）确认正确**；问题在"读回来"这一侧，或无层候选两个：
(a) 读引擎发出的 AR 地址/size 与写入不一致；(b) MIG 侧该笔写在读之前未提交（但 B 响应已回、M3/M4
都过，故 (a) 可能性更大）。按 §6a 记 **L1 假说**，不写成定论。

下一轮的两条判别实验（都不需要重新实现，只跑仿真）：
1. 在 TB 里**绕过读引擎**直接发一笔 AR 读地址 0、arlen=3、arsize=6，看 MIG 返回什么
   —— 一次分开"MIG 没写进去"与"读引擎地址错"。
2. 打印读引擎的 `m_axi_araddr/arlen/arsize` 与 `desc_data` 的 slot 字段做对照。

**R2 第 6 轮：根因定位（L2 对照）**

三个探针同时对齐：

```text
WBEAT0 addr=00000000 strb=ffffffffffffffff data_lo=0e0d0c0b0a090807   <- 写入正确
ARBEAT0 addr=00000000 len=3 size=6 burst=1                            <- 读请求与写地址一致
RBEAT0 data_lo=0000000000000000 (want 0807060504030201)               <- 读回全零
```

写地址 = 读地址 = 0、size/len 合法、`wlast` 每拍都置 1（`relay17_ddr_wr.v:250` AWLEN=0 的设计），
但读回是 0 ⇒ **不是地址/协议错，是 DDR 引脚上没接器件模型**：
`tb_mig_path.v` 把 `c0_ddr4_dq/dqs/dm/adr...` 全部声明成 wire 后**悬空**，
而 MIG IP 内部**不含** DRAM 器件模型（模型在 IP 包的 tb 目录里）：

- `D:/vavido/Vivado/2023.1/data/ip/xilinx/ddr4_v2_2/data/dlib/ultrascale/ddr4_sdram/tb/ddr4_sdram_model_wrapper.sv`
- `.../tb/ddr4_model/ddr4_model.sv`
- 另有 `ddr_responder_v1_0` 的轻量响应器（只回数据、不做真实时序），适合快速判"通不通"

⇒ 无器件时写被 AXI 接收、读返回 0，与观测完全相容（L2：写入侧与读出侧各有一个方向的正证据）。

**下一轮修法**：在 `tb_mig_path` 里实例化 `ddr4_sdram_model_wrapper`，按 MIG 例程的引脚映射
接到 `c0_ddr4_*`；或用 `ddr_responder` 做第一层"通不通"判据，再上完整器件模型。

**R2 第 7 轮：MIG 模型侧判据打通（`TEST PASSED`）**

`scripts/run_mig_example_sim.tcl`：`open_example_project` 展开 ddr4_0 例程 →
显式 `open_project / close_project` 切到例程工程（**不切的话 launch_simulation 跑的
仍是本工程 sim_1，实测 top=tb_mig_path**）→ 仿真到 `TEST PASSED`：

```text
MIGEX_OPENED D:/fpga/.tmp/mig_ex/ddr4_0_ex/ddr4_0_ex.xpr current=ddr4_0_ex
MIGEX_SIM_FILESET sim_1=sim_1 top=sim_tb_top
MIGEX_LAUNCHED
TEST PASSED
MIGEX_RUN_DONE
```

⇒ 2023.1 生成的 MIG 仿真模型 + DDR4 器件模型在本机（同一 part、同一 MIG 配置）能完成
真实写/读往返并通过例程自带的流量发生器自检。这条补上了"模型能不能跑"的怀疑。

R2 的三段判据现状：
1. **MIG 模型 + DDR4 器件**：✅ 例程 `TEST PASSED`
2. **我方引擎 ↔ 真实 MIG AXI**：✅ `tb_mig_path` 里校准完成、写拍（地址 0、strobe 全 1、
   数据正确、wlast 每拍置 1）、读请求（地址 0、len=3、size=6、burst=INCR）、描述符 256 B、
   槽回收全部正确
3. **逐字节**：行为级 AXI 从机下 ✅（`tb_relay17` 21/21）；真实 MIG 下 ✗ —— 因为
   `tb_mig_path` 的 DDR4 引脚**没接器件模型**，读回必然是 0（不是引擎缺陷）

⇒ 要把 R2 收敛成"单个 TB 内完整闭环"，下一轮在 `tb_mig_path` 里按例程 `sim_tb_top`
的写法实例化器件模型（模型文件在 `D:/vavido/Vivado/2023.1/data/ip/xilinx/ddr4_v2_2/...`
与例程工程里），或直接把引擎挂到例程的 `sim_tb_top` 上。
