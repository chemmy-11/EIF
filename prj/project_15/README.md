# project_15 — prj15 v2.0 中继板 B（三光口 + GE1，常开固定转发）

> 对应 EIF issue #24（构建任务书）与 #25（上板工单）。**本目录是构建侧工程**，
> 板测结论不在这里填写，见后续上板工单。

## 这是什么

从 EIF 提交 `cbfd3045`（D-fix 共同 RTL，prj13 双光口 A/B 已实板验证）起独立派生，
新增**第三个 Aurora 64b/66b 核**（SFPC = GT X1Y10），把中继板 B 做成：

```
PC1 → 源板 A →(L1 光纤)→ B.SFPA ──逐 beat 透传──> B.SFPB →(L2 外部双工光纤)→ B.SFPC
                                                                              │
                                                                        IPv4 加头 → B.GE1 → PC2
PC2 业务 ACK → B.GE1 → 剥 14 B 头 → B.SFPC →(L2 反向)→ B.SFPB →(L1 反向)→ B.SFPA → 源板 A → PC1
```

- 三个光口在**同一个 GT quad X1Y2**：SFPA=X1Y11、SFPB=X1Y9、SFPC=X1Y10，
  共享 MGTREFCLK1_226（T6/T5，156.25 MHz）与同一个 GT_COMMON（PITFALLS #6）。
- L1（A↔B）**逐 beat 透传**，源板 A 的 L1 协议端到端不变 —— 冻结配对
  `A a4d558b9` / `B 135eb061` 中的 A 侧不需要重建。
- **结构性约束**：SFPC RX 只有一条出口 = GE1 TX，不进入任何中继发送队列；
  GE1 RX 只有 `dst_ip == PEER_IP(10.10.0.1)` 的 IPv4 包被转发，其余按原因计数丢弃。
- 本版**不用 DDR、不用 MicroBlaze、不用 UDP/ARP 栈**：队列全部是片上 FIFO
  （4 × 73 bit × 1024 beat 异步 FIFO + 1 × 2×2048 B 整帧乒乓缓冲）。
  统一 DDR 任务容量 / TxGate / 双板时窗控制属后续阶段。

## 目录

```
prj/project_15/
├── rtl/                  # 本工程 RTL（relay3_*）+ 从 D-fix 复用的模块
│   ├── aurora_shared/    # prj13 D-fix 共享逻辑 + 第三核 support_shared 派生
│   ├── p2/               # prj13 D-fix 的 IPv4 提取（进综合）/ eth_rewrap（仅参考，不进综合）
│   └── rgmii/            # prj13 D-fix 的 RGMII 收（rgmii_rx_fix2，IDELAY 1250ps）
├── ip/                   # 三个 Aurora XCI（0=X1Y11 / 1=X1Y9 / 2=X1Y10）
├── vendor/verilog-ethernet/  # MIT 第三方 GE1 MAC（提交 77320a94，见 VENDOR.md）
├── xdc/                  # 引脚 + 时钟 + 时钟组
├── scripts/              # 建工程 / 综合 / 实现 / 仿真
├── sim/                  # 定向 TB
├── docs/                 # 端口清单、VIO 口径、构建记录
└── out/                  # 构建产物（gitignore）
```

## 构建（纯 ASCII 路径，Vivado 2023.1，器件 xcku060-ffva1156-2-i）

```powershell
$env:TEMP='D:\fpga\.tmp'; $env:TMP='D:\fpga\.tmp'
# 1) 建工程（含三个 Aurora IP 与四个 VIO 的生成，约 90 s）
vivado -mode batch -source scripts\create_project.tcl -notrace
# 2) 综合（约 10 min）
vivado -mode batch -source scripts\build_synth.tcl -notrace
# 3) 实现 + 位流 + 报告（约 30–60 min）
vivado -mode batch -source scripts\build_impl.tcl -notrace
```

产物：`out/relay3_top.bit` + `out/relay3_top.ltx`（**同次成对**）+ 各类报告。

## 关键事实（别凭记忆改）

| 项 | 值 | 出处 |
|---|---|---|
| 器件 | `xcku060-ffva1156-2-i` | 与 prj13/prj14 一致 |
| 光口 ↔ lane | A=X1Y11 / B=X1Y9 / C=X1Y10 | 三个 XCI 的 `C_START_LANE` |
| SFPC 控制脚 | J25 / M26 / M25（LVCMOS33） | 官方 Aurora 例程 exdes.xdc:95,99,103 |
| GT 参考钟 | MGTREFCLK1_226 T6/T5 156.25 MHz | IBERT 实测 + prj13 XDC |
| GE1 | RGMII，AC31 等，LVCMOS18 | prj13 D-fix XDC |
| 板 MAC / 对端 PC MAC | `02:00:00:00:0B:01` / `A8:2B:DD:76:DF:A2` | prj13 D-fix `BOARD_B` 参数组 |
| PEER_IP | `10.10.0.1`（PC1） | prj13 开工手册 §8 |

## 状态

- [x] 工程骨架 + 三核 IP + VIO 生成（2026-12-07）
- [x] 定向仿真 **19/19 PASS**（`TB_RESULT: PASS`，见 `docs/BUILD_prj15_2026-12-07.md` §4）
- [x] 清洁目录复跑：综合 → 实现 → 位流 + LTX（**WNS +0.138 / WHS +0.030 / WPWS +0.242**，0 失败端点）
- [x] 签核报告：DRC 0 Error（4 Warning 全在 dbg_hub）、check_timing 0 缺口、CDC 逐条说明
- [ ] 上板（issue #25 的 S0 窗口；本仓库不填写板测结论）
- [ ] EIF Release 发布（**当前阻塞：本机 GitHub 账号 ljh888666 对 chemmy-11/EIF 只有 pull 权限**，
      `GET /repos/.../repositories` 返回 `"push": false`；套件已就绪，需仓库写入权限后上传）
