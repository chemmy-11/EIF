# prj15 v2.0 中继板 B — 公开操作说明（角色：中继/板 B）

> 对应 EIF issue #24 交付物 / issue #25 上板工单。**本文件面向现场操作**，
> 只写"怎么用"，判据与结论在工单里回填。

## 0. 套件内容

```
prj15_relay_v2_kit_20261207/
├── bit/relay3_top.bit              # 位流（同次构建，**这是唯一要烧的文件**）
├── bit/relay3_top.ltx              # 与位流成对的 VIO 探针文件
├── docs/OPS_prj15_relay_v2.md      # 本文件（现场操作）
├── docs/VERIFY_prj15_vio.md        # VIO probe 位图与对账口径（probe 下标以它为准）
├── docs/PORTS_prj15_2026-12-07.md  # 端口/版本/跨域清单
├── docs/BUILD_prj15_2026-12-07.md  # 构建记录（时序/资源/DRC/CDC/仿真）
├── docs/REPORT_issue24_20261207.md # issue #24 回报正文草稿
├── reports/                        # post-route 原始报告（时序/DRC/CDC/check_timing/资源/时钟）
├── logs/                           # 建工程/综合/实现/仿真原始日志
├── scripts/verify_kit.ps1          # SHA-256 + 成对性校验
└── SHA256SUMS.txt                  # 逐文件 SHA-256
```

**本设计不需要 ELF / Vitis / MicroBlaze**。烧位流即工作。

**回退入口（D-fix 冻结配对）**：A `a4d558b9` / B `135eb061` 及其同次 LTX、共用
`BA3C0220` ELF —— 按 issue #24 冻结，取件入口与哈希以 EIF 历史 Release / 工单为准，
**本套件不重复打包**。回退步骤：停流 → 按 prj13 D-fix 的原启动流程烧回配对 → 重新
建链 → 用同一业务向量复跑，确认回到基线后再继续。

## 1. 取件与校验

1. 从 EIF 固定 tag 的 Release 下载 zip；解压到**纯 ASCII 路径**（Vivado / 脚本都怕中文路径）。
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

| 项 | 值 |
|---|---|
| PC2 网卡 IP | `10.10.0.2/24` |
| 静态邻居 | `10.10.0.1` → `02-00-00-00-0B-01`（**永久/静态**，避免 ARP 超时） |
| 业务目标 IP | `10.10.0.1`（PC1） |
| MTU | 1500 |

```powershell
# 示例（管理员）
New-NetIPAddress -InterfaceAlias '以太网' -IPAddress 10.10.0.2 -PrefixLength 24
New-NetNeighbor  -InterfaceAlias '以太网' -IPAddress 10.10.0.1 -LinkLayerAddress 02-00-00-00-0B-01 -State Permanent
```

> 中继板本身**不响应 ARP**（本版最小诊断，无本地协议栈）。PC2 必须用静态邻居，
> 否则发往 10.10.0.1 的帧会因 ARP 失败而根本不出网卡。

## 4. 烧录

```powershell
# Vivado 2023.1 Hardware Manager（或 hw_server 批处理）
open_hw_manager
connect_hw_server -url localhost:3121
open_hw_target
current_hw_device [lindex [get_hw_devices] 0]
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
| 开始时 `vio_a.probe_in1`（b2a_flush）可能 +1 | 上电时 FIFO 里的残留被 drain，属正常 |

## 7. 明确不支持（别按老经验操作）

- 不支持 DDR 存取 / 大帧缓存：本版是片上 FIFO 直转，**不做**存储转发到 DDR。
- 不支持板本地 ARP/ICMP/UDP 回应：中继板对 PC2 是"透明的"，不响应任何本地协议。
- 不支持运行时改角色/参数（无 VIO 输出探针、无 MicroBlaze）。
- 反向 ACK 是**透明转发**：不改端口号、不改 IP/UDP 校验和。

## 8. 出问题时先看这里

| 症状 | 首查 |
|---|---|
| `led_link` 不亮 | 三个 channel_up 分别读 VIO status；确认 SFPB↔SFPC 外部光纤收发交叉正确 |
| 有链路但 PC2 收不到 | `vio_mac.in8`（ge_rx_frames）是否有增量；`vio_c.in6`（c_rx_frames）是否有增量；`vio_mac.in5`（ge_drop_dst）是否在涨（说明 PC2 发的不是 10.10.0.1） |
| PC2 收得到但 PC1 收不到 | `vio_mac.in2`（ack_fwd）是否与 PC2 实发一致；`vio_c.in4`（c_tx_frames）是否同步；`vio_a.in4`（a_tx_frames）是否跟进 |
| 计数不涨但有流量 | 先确认读的是同一个 VIO 实例、同一个 probe 下标；**下标映射以 `docs/VERIFY_prj15_vio.md` §2 为准**（probe_in0 是拼接向量最右项，不是表头那项） |
