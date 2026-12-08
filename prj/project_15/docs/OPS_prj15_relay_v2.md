# prj15 v2.0 中继板 B — 公开操作说明（角色：中继/板 B）

> 对应 EIF issue #24 交付物 / issue #25 上板工单。**本文件面向现场操作**，
> 只写"怎么用"，判据与结论在工单里回填。

## 套件内容

```
prj15_as0_board_b_kit_20261208/
├── bit/relay3_top.bit              # 位流（同次构建，**这是唯一要烧的文件**）
├── bit/relay3_top.ltx              # 与位流成对的 VIO 探针文件
├── docs/OPS_prj15_relay_v2.md      # 本文件（现场操作）
├── docs/VERIFY_prj15_vio.md        # VIO probe 位图与对账口径（probe 下标以它为准）
├── docs/PORTS_prj15_2026-12-07.md  # 端口、版本和跨域清单
├── docs/RELEASE.md              # 固定源码、正式出件哈希和离线放行结果
├── reports/                        # post-route 原始报告（时序/DRC/CDC/check_timing/资源/时钟）
├── logs/                           # 建工程/综合/实现/仿真日志
├── scripts/verify_kit.ps1          # SHA-256 + 成对性校验
└── SHA256SUMS.txt                  # 逐文件 SHA-256
```

**本设计不需要 ELF / Vitis / MicroBlaze**。烧位流即工作。

**回退入口（D-fix 冻结配对）**：A `a4d558b9` / B `135eb061` 及其同次 LTX、共用
`BA3C0220` ELF。PC1/PC2 使用各自已归档的原件，按 [历史收窗登记](https://github.com/chemmy-11/EIF/issues/13#issuecomment-7038313880) 核对配对和哈希。实际使用的源端工件按 [S0 签收单](https://github.com/chemmy-11/GSnFPipe-FPGA-PP/issues/47) 确认。
回退时先停流，按 D-fix 原流程烧回配对并下载 ELF，切到 DMA，重新建链后用同一业务向量复跑。

## 1. 取件与校验

1. 从 EIF 固定 tag 的 Release 下载 ZIP 和 `.zip.sha256`，用 `Get-FileHash -Algorithm SHA256 <ZIP>` 对照侧车后解压到纯 ASCII 路径。
2. 校验：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\verify_kit.ps1
# 通过时最后一行：KIT_VERIFY: PASS
```

3. 把 `bit/relay3_top.bit` 与 `bit/relay3_top.ltx` 的 SHA-256 与工单正文对照，
   两者必须是**同一次构建**（本套件里成对）。

## 2. 接线（开窗前核对）

| 段 | 接法 | 现场必验 |
|---|---|---|
| L1 | 源板 A 的 SFPA ↔ 中继板 B 的 **SFPA** | 双工、模块速率 10G、tx_disable=0 |
| L2 | 中继板 B 的 **SFPB ↔ SFPC**（同一块板两个口，外部双工光纤） | **本方案特有**，必须现场确认收发交叉正确 |
| GE1 | 中继板 B 的 GE1 ↔ PC2 网卡 | 千兆全双工、静态地址（见 §3） |

- 三个口都在同一 GT quad，位流里固定为 A=X1Y11 / B=X1Y9 / C=X1Y10；
  插错口 = 链路起不来（`led_link` 不亮）。
- SFP 控制脚由位流固定：`tx_disable=0`、`RS0=RS1=1`（10G 高速档），无需外部跳线。

## 3. PC2 侧网络配置

网卡、地址、静态邻居、业务 UDP 端口和 MTU 以 [S0 签收单](https://github.com/chemmy-11/GSnFPipe-FPGA-PP/issues/47) 的配置为准。开工时把配置与固定源码中继顶层的 `PEER_IP`、`BOARD_MAC`、`PC_MAC` 对账。PC2 的业务应答通过静态邻居发出，中继 FPGA 仅处理符合条件的 IPv4 帧。

## 4. 烧录

```tcl
# Vivado 2023.1 Hardware Manager Tcl Console
open_hw_manager
connect_hw_server -url localhost:3121
get_hw_targets
# 以 S0 实物和 JTAG 清单找到目标。先选目标，再打开并枚举器件。
open_hw_target <已核对的JTAG目标>
get_hw_devices
current_hw_device <已核对的器件对象>
set_property PROBES.FILE {<套件路径>/bit/relay3_top.ltx} [current_hw_device]
set_property PROGRAM.FILE {<套件路径>\bit\relay3_top.bit} [current_hw_device]
program_hw_devices [current_hw_device]
# 成功标志：End of startup status: HIGH
```

- 目标器件 `xcku060-ffva1156-2-i`；**烧之前核一遍 JTAG 序列号与实物板号**（S0 签收单）。
- 烧完**不需要**加载 ELF。

## 5. 观测

1. 打开 `bit/relay3_top.ltx`，会看到 4 个 `hw_vio_*`（vio_a / vio_b / vio_c / vio_mac）。
2. probe 含义与对账口径见 `docs/VERIFY_prj15_vio.md`；要点：
   - 判据一律用**读数的增量**（读前 / 读后），不是绝对值；
   - 每域 status 字的 bit0..4 = channel_up / lane_up / hard_err / soft_err / gt_pll_lock；
   - `*_drop_frames` 非 0 = 该段过载或链路抖动，先降档再复测。
3. 板载 LED：
   - `led_link`（T23）常亮 = 三个 channel_up 同时为 1；
   - `led_loop`（T22）= GE1 收发帧计数的第 8 位（有流量时可见变化，但不是逐帧闪烁）。

## 6. 第一次上电的正常现象

| 现象 | 说明 |
|---|---|
| 三个口都插好后 `led_link` 亮 | 三核 channel_up 均 1（VIO status bit0=1） |
| L2 只有 B↔C 光纤、没有对端设备时也能 channel_up | L2 是**本板自环**（PB↔PC），链路两端都在本板 |
| 试次起止计数 | 三核和 GE1 就绪后先记一份基线；试次中清空计数增加时，保留链路状态及队列证据 |

## 7. 明确不支持（别按老经验操作）

- 不支持 DDR 存取 / 大帧缓存：本版是片上 FIFO 直转，**不做**存储转发到 DDR。
- 不支持板本地 ARP/ICMP/UDP 回应：中继板对 PC2 是"透明的"，不响应任何本地协议。
- 不支持运行时改角色/参数（无 VIO 输出探针、无 MicroBlaze）。
- 反向 ACK 是**透明转发**：不改端口号、不改 IP/UDP 校验和。

## 8. 出问题时先看这里

| 症状 | 首查 |
|---|---|
| `led_link` 不亮 | 三个 channel_up 分别读 VIO status；确认 SFPB↔SFPC 外部光纤收发交叉正确 |
| 有链路但 PC2 收不到 | 先核 `vio_a.in6`、`vio_b.in4`、`vio_c.in6`、`vio_mac.in1`，找出沿正向链路第一个计数不一致的位置 |
| PC2 收得到但 PC1 收不到 | 核对 PC2 抓包、`vio_mac.in8`、`vio_mac.in6`、`vio_mac.in2`，再沿 `vio_c.in4` → `vio_b.in6` → `vio_a.in4` 对账 |
| 计数不涨但有流量 | 先确认读的是同一个 VIO 实例、同一个 probe 下标；**下标映射以 `docs/VERIFY_prj15_vio.md` §2 为准**（probe_in0 是拼接向量最右项，不是表头那项） |
