# EIF #24 回报草稿（PC1 侧构建，2026-12-07）

> 本文件是**可粘贴到 issue #24 的回报正文**草稿。发布 Release 前请先确认仓库写入权限
> （本机账号 `ljh888666` 对该仓库只有 pull，见 §7）。

## 一、结论

v2.0 中继板 B（三光口 + GE1）构建已完成，**可上板候选**：

- 清洁目录复跑：源基线 `cbfd3045` → 建工程 → 综合 → 实现 → 位流 + LTX，全流程无错误。
- 时序：**WNS +0.138 ns / WHS +0.030 ns / WPWS +0.242 ns**，0 失败端点。
- DRC **0 Error**（4 Warning 全在 `dbg_hub` 内部）；`check_timing` 0 缺口。
- 定向仿真 **19/19 PASS**（`TB_RESULT: PASS`）。
- 位流与 LTX **同一次构建成对**，四个 VIO 全在 LTX 里。

## 二、构建输入

| 项 | 值 |
|---|---|
| 源 commit | `cbfd304549d9523c2b474b90ef28c7ec85bbae09`（D-fix 共同 RTL；prj13 RTL 与 r2 分支 0 diff） |
| Vivado | 2023.1（SW Build 3865809） |
| 器件 | `xcku060-ffva1156-2-i` |
| 顶层 | `relay3_top` |
| IP | `aurora_64b66b` v12.0 ×3（X1Y11 / X1Y9 / X1Y10，共享 MGTREFCLK1_226 + 单 GT_COMMON）、`vio` v3.0 ×4 |
| 约束 | `xdc/relay3_board.xdc`（SFPC 控制脚 J25/M26/M25 出处：官方 exdes.xdc:95,99,103） |
| 工程 | `prj/project_15/` |

## 三、数据面实现（对应任务书的规格表）

| 入口 | 实现 | 仿真证据 |
|---|---|---|
| B.SFPA RX → B.SFPB TX | 73 bit×1024 帧保留异步 FIFO，逐 beat 透传（tlast/tkeep 随行），不改一个字节 | T1：字节级一致 + 计数 +1 |
| B.SFPC RX → B.GE1 TX | 独立 FIFO → unpack → 加 14 B 以太头 → vendor MAC（补零/FCS） | T3：142 B 帧、头/载荷逐字节、FCS 校验通过 |
| GE1 RX 业务 ACK → SFPC TX | 整帧缓冲 → IPv4 提取 → 仅 `dst_ip==PEER_IP` 转发 → 打包 → SFPC TX | T4：IP 逐字节一致；T5：非目的地址丢弃且无出口 |
| SFPC 入口不回灌中继 | 结构性：SFPC RX 只有一条出口到 GE1 | T6：T3/T4 期间 A/B TX 帧数不变 |
| 复位 / 坏帧 | 各域 2FF 复位；坏 FCS 帧在缓冲层排空 | T7 / T8 |

**队列**：本版不用 DDR —— 4 × 73 bit × 1024 beat 异步 FIFO + 1 × 2×2048 B 整帧乒乓缓冲。

## 四、时序 / 资源 / DRC / CDC

| 项 | 值 |
|---|---|
| WNS / TNS | **+0.138 ns** / 0.000（0 失败 / 160843 端点） |
| WHS / THS | **+0.030 ns** / 0.000（0 失败 / 160827） |
| WPWS / TPWS | **+0.242 ns** / 0.000（0 失败 / 66348） |
| 资源 | LUT 31,775（9.58%）、FF 60,209（9.08%）、BRAM 3、DSP 0、IOB 27、GTHE3 3 通道 + 1 common |
| DRC | 0 Error / 4 Warning：`PDCN-1569`×3 + `RTSTAT-10`×1，全在 `dbg_hub` |
| check_timing | no_clock 0、unconstrained_internal 0、loops 0 |
| CDC | CDC-1 464（异步 FIFO 双口 RAM 读出 → Aurora TX，格雷指针 FIFO 本身即 CDC 元件）；CDC-2/5 共 11 条缺 ASYNC_REG（`async_fifo` 按 D-fix 逐字节复用，未加属性）；CDC-3 99 / CDC-9 14 合规 |

时钟例外：三组 `set_clock_groups -asynchronous`（eth_rxc / gt_refclk 含派生 / init_clk）；
CDC 逐条依据见 `prj/project_15/docs/BUILD_prj15_2026-12-07.md` §6。

## 五、工件（同次构建）

| 文件 | 大小 | SHA-256 |
|---|---|---|
| `relay3_top.bit` | 10,097,697 B | `3A5942169842570D6185465B00B34358C546931108C3D348CE24E63CE247518B` |
| `relay3_top.ltx` | 212,645 B | `C02B25A2F21A1C556F597FE81820607C0F26D48C0A1A0745496DE6476819F555` |

- 位流头：`relay3_top;COMPRESS=TRUE;UserID=0XFFFFFFFF;Version=2023.1`，器件 `xcku060-ffva1156-2-i`，
  构建时间 2026-12-07 15:41:44（`parse_bit_header` 离线核验）。
- LTX 内含 4 个 VIO（`u_vio_a/b/c/mac`），probe 定义见 `docs/VERIFY_prj15_vio.md`。
- **不需要 ELF**：无 MicroBlaze / Vitis / DDR，烧位流即工作。

## 六、套件与校验

```
prj15_relay_v2_kit_20261207.zip   （大小与 SHA-256 见 zip 旁的 .sha256 文件 / Release 正文）
├── bit/relay3_top.bit / relay3_top.ltx          （同次构建成对）
├── docs/{OPS,VERIFY,BUILD,PORTS,REPORT,README}.md
├── reports/  10 份原始报告（含 5.6 MB 的 post-route timing summary）
├── logs/     create_project / build_all / run_sim / synth_1 / impl_1 原始日志
├── scripts/verify_kit.ps1
└── SHA256SUMS.txt   （24 个文件，逐条 SHA-256）
```

本机实测：解包后 `verify_kit.ps1` 输出 `FILES_CHECKED 24` / `KIT_VERIFY: PASS`。

## 七、阻塞项（需要仓库侧动作）

**发布 Release 被权限阻塞**：本机 GitHub 账号 `ljh888666` 对 `chemmy-11/EIF` 实测
`GET /repos/chemmy-11/EIF` → `"permissions": {"pull": true, "push": false}`，
无法创建 tag/Release/上传资产。套件已就绪（见 §6），获得写入权限后即可：
建 tag → 上传 zip + bit + ltx → 正文回填 §5/§6 的大小与 SHA-256。

## 八、未测 / 边界

- **未上板**：本节所有结论均为离线（xsim + 静态/时序报告）；SFPB↔SFPC 外接光纤、
  三核同 quad 实际 GT 训练、RGMII 引脚相位必须在 #25 的 S0 窗口实测。
- 反向 ACK 只做透明转发（未启用"固定简化返回"）。
- DDR 任务容量 / TxGate / 双板时窗：按任务书属后续阶段，本版不做。
- LTX 的 VIO probe 名以 LTX 实际内容为准（`parse_ltx` 工具只枚举 ILA，VIO 需
  Hardware Manager 打开 LTX 查看）。
