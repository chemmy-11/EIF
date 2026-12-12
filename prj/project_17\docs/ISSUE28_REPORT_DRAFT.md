# EIF #28 回填草稿（PC2 / prj17 / A-S3）

> 用法：R1 完成后把状态表填满再贴到 issue #28。本文件所有数字都来自本机实测，
> 每条带证据路径。缺板项单列。

## 0. 提交与分支

- 基线：EIF `9dc12146`（issue #28 固定版本）
- 分支：`ljh888666/EIF : prj17-as3-pc2-20261212`
- 提交：`1de6a7224a898a4cbd082316baa9c656b08d4fc8`（62 文件，父提交=上游 `9dc12146`）
- PR：https://github.com/chemmy-11/EIF/pull/29 （draft）
- 说明：本机无 git CLI，分支经 GitHub Git Data API 等价推送；`chemmy-11/EIF` 对本账号只读
  （`permissions.push=false`），故走 fork + PR。

## 1. 接口引用（共同版）

| 项 | 版本 |
|---|---|
| S0 配置/控制接口 | `S0-v2-rc1 / S0C1`（GSnFPipe-FPGA-PP `e8c38b48`） |
| 冻结向量 | `110265b3`，380 报文，10 用例 |
| 业务身份 | 板 B `10.10.0.12`，MAC `02:00:00:00:0B:01`；PC2 `10.10.0.2`，NIC `A8:2B:DD:76:DF:A2` |
| UART | 115200 8N1，帧 `S0C1\|board\|gate\|run\|cmd\|verb\|args\|CRC32\n` |

## 2. R1–R6

| 项 | 状态 | 证据 |
|---|---|---|
| R1 工程实现 | **PASS**（WNS +0.005 / WHS +0.024，TNS=THS=0，失败端点 0；bitgen 前 DRC 0 Error） | `out/impl_*.rpt`、`docs/R1_EVIDENCE.md` |
| R2 DDR 路径 | **部分**：功能路径仿真通过（行为级 AXI RAM）；**MIG 仿真模型 + DDR memory model 全路径未做** ⇒ 不判通过 | `out/sim/xsim.log` |
| R3 端口与容量 | 离线核心通过（出口隔离/容量拒绝/逐字节） | 同上 |
| R4 门控与控制 | 离线门控通过（预算不足不放行、关门驻留、开窗交付）；固件级 API 未上板 | 同上 |
| R5 套件复核 | **PASS**：28 文件解包逐文件 SHA-256 全一致，bit/LTX/XSA/ELF 同一次构建链 | `out/kit/prj17_relay_g2_kit_20261212.zip` |
| R6 上板本端自验 | `BLOCKED(无硬件窗口)` | — |

## 3. R1 数字（填充位）

| 项 | 值 | 来源 |
|---|---|---|
| 综合 | `synth_design Complete`，0 error / 0 critical warning | `vivado/prj17.runs/synth_1/runme.log` |
| 资源 | BRAM 64/1080 (5.93%)、IOB 144/520 (27.69%)、DSP 5/2760 (0.18%) | `out/synth_utilization.rpt` |
| 后布线 WNS | **+0.005 ns**（TNS 0.000，失败端点 0） | `out/impl_timing_summary_routed.rpt` |
| 后布线 WHS | **+0.024 ns**（THS 0.000，失败端点 0） | `out/impl_timing_summary_hold.rpt` |
| Pulse width | 报告已生成（`report_pulse_width` 无违例表项） | `out/impl_pulse_width.rpt` |
| CDC | CDC-1 Critical 175→**43**（自研 RTL 只剩 9 条，其余在 vendor IP 内）；CDC-3 Info 303 | `out/impl_cdc.rpt` |
| DRC | bitgen 前 **0 Error**（`uart_rxd` PDRC-203 已用 `UNAVAILABLE_DURING_CALIBRATION` 承认） | `out/impl_drc.rpt` |
| 资源 | BRAM 64/1080、IOB 144/520、DSP 5/2760 | `out/impl_utilization_placed.rpt` |
| 器件/顶层 | `xcku060-ffva1156-2-i` / `relay17_top` | `out/impl_io.rpt` |
| bit / LTX | 12,571,054 B / 155,924 B（同一次实现） | `out/relay17_top.bit|.ltx` |
| XSA / ELF | 3,475,756 B / 70,484 B（ELF sha256 `2c5b15c1…62b87c6`） | `out/prj17_mb_ctrl.xsa`、`fw/build/prj17_ctrl/Debug/prj17_ctrl.elf` |

## 4. 本轮修掉的设计缺陷（可复核）

1. **G2 门控死锁**：`frame_ready` 原取自输出 FIFO 非空，而 FIFO 需许可后才被填充。
   → 新增 `desc_avail`（描述符 FIFO 非空）经 `xpm_cdc_single` 跨到 clk_b。
2. **写引擎帧首拍丢失**：`have_slot` 本拍末才置位，首拍不写入累加器 ⇒ 内容整体错位
   （长度仍正确，极其隐蔽）。→ 改组合条件 `acc_we`。
3. **GE1 RX sop 错拍**：`rx_sop <= mac_rx_start` 晚一拍，`relay3_rx_buf` 丢帧。
   → 按 prj15 `relay3_core.v:158-165` 用 `rx_in_frame` 生成。
4. **NSTD-1 阻塞出流**：`c0_ddr4_dm_dbi_n` 顶层缺 IOSTANDARD（MIG 的 `par/ddr4_0.xdc`
   用带引号位名，顶层未覆盖）。→ 顶层 XDC 显式补 `POD12_DCI`。
5. **2023.1 API 差异**：`xpm_cdc_handshake` 无 `src_rst/dest_rst/src_active`；`xpm_fifo_*`
   无 `WIDTH` 参数；`synth_design -rtl` 不解析 OOC IP。均按本机实测改正。

## 5. 判据提示（需上游确认）

冻结发送端 `b2_reliable_udp.py` 在**零 DATA ACK** 下不可能发满 58 片：窗口默认 8、硬上限 32
（`:39,41`），窗口推进只依赖 ACK（`:237-257`），第 33 片起的首传永不发生；A-S0 板上实跑为
`window=1`（`s514v2_A_relay3.json`）。按任务书「缺证据记 BLOCKED」，issue #28 第 4 项
（正式 64 KiB 整任务错位试次）应记 `BLOCKED`，除非 B 组交付新发送端。

## 5b. 套件

- ZIP：`prj17_relay_g2_kit_20261212.zip`，**7,239,608 B**，SHA-256
  `813b007322f922c5001ee62f845af6a550226dd6b216e811cedff645257f5b04`
- 内容 28 文件：`bit/`（bit+ltx+xsa）、`fw/`（elf）、`docs/`、`reports/`（15 份）、`scripts/`、`SHA256SUMS.txt`
- 复验：`verify_kit.ps1 -Zip <zip>` → `KIT_CHECKED 28` + `KIT_VERIFY: PASS`

## 6. 复跑入口

```text
vivado -mode batch -source prj/project_17/scripts/create_project.tcl
vivado -mode batch -source prj/project_17/scripts/build_synth.tcl
vivado -mode batch -source prj/project_17/scripts/build_impl.tcl
vivado -mode batch -source prj/project_17/scripts/run_sim.tcl
```
判成败按标记行：`CREATE_PROJECT_TCL_OK` / `SYNTH_OK` / `IMPL_OK` / `BIT_OK` / `TB_RESULT: PASS`。
