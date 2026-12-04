# vendor/verilog-ethernet — 第三方源码冻结清单

本目录存放 prj14 GMII MAC 用到的第三方开源 RTL。按 M1 构建计划 §3.1 第 2 条要求「以源码固定提交和 MIT 声明入清单」维护。

## 来源

| 项 | 值 |
| --- | --- |
| 仓库 | `https://github.com/alexforencich/verilog-ethernet` |
| 固定提交 | `77320a9471d19c7dd383914bc049e02d9f4f1ffb`（2025-02-27T23:50:25Z，master 当时 HEAD） |
| 许可 | MIT，全文见本目录 `COPYING` |
| 取件方式 | GitHub contents API 按提交取原字节（raw.githubusercontent.com 在本机 TLS 握手失败，故走 `api.github.com/repos/.../contents/<path>?ref=<sha>`，base64 解码） |
| 取件日期 | 2026-12-03 |

## 文件清单与 SHA-256（取回后本地实测）

| 文件 | 字节 | SHA-256 |
| --- | ---: | --- |
| `rtl/axis_gmii_rx.v` | 10,593 | `70D8E8C8EBFD22B8B1FFED7C077864C1944217A3E844F79CD3807CC41CF449D7` |
| `rtl/axis_gmii_tx.v` | 13,673 | `6803D245A1482269F234F84D00739A23ECDEB4CA06340570454AD78F98550229` |
| `rtl/lfsr.v` | 16,327 | `5502C8203B0DFC7246C1A2DE93E60C199DED3C1D7840B106350D714F72A9A079` |
| `COPYING` | 1,062 | `8EA57F95365E9B16A5B516F422B71269183A1AE53BAB5878AE6D69039E58FE77` |

## 为什么只要这四个文件

| 文件 | 作用 | 依赖 |
| --- | --- | --- |
| `axis_gmii_rx.v` | GMII 解帧：前导码/SFD 剥离、`RX_DV`/`RX_ER` 采样、FCS 计算与判定，输出 8 位 AXI-Stream 帧 | 只依赖 `lfsr` |
| `axis_gmii_tx.v` | GMII 组帧：前导码/SFD、最小帧填充（`ENABLE_PADDING`）、FCS 生成、IFG 控制 | 只依赖 `lfsr` |
| `lfsr.v` | 两者的 CRC-32 引擎，实例化参数 `LFSR_WIDTH=32` / `LFSR_POLY=0x4c11db7` / `LFSR_CONFIG="GALOIS"` / `LFSR_FEED_FORWARD=0` | 无 |
| `COPYING` | MIT 许可全文 | — |

两个 MAC 的 `DATA_WIDTH` 断言要求 8（GMII 字节宽），与本板 RGMII→GMII 转换后的接口一致；`initial` 块里的 `$error`/`$finish` 在综合时被忽略，不产生综合副作用。

## 未取件的相邻模块（刻意不引入）

| 模块 | 不引入理由 |
| --- | --- |
| `axis_gmii_rx` 的 PTP 分支 | `PTP_TS_ENABLE=0`，接口宽度退化为 `USER_WIDTH=1`，不需要 PTP 时间戳链 |
| `axis_arb_mux` / `axis_dwidth_converter` 等 | 首版队列与位宽转换自己实现，避免引入未评估的仲裁延迟 |
| `eth_mac_1g_*` / `eth_mac_1g_rgmii_*` | 本设计用 `axis_gmii_rx/tx` + 自写 `rgmii_if`；该系列内部含自己的 RGMII 延迟参数，与计划 §3.3 的自标定 I/O 约束路线冲突 |

## 改动纪律

- 本目录文件**不许改**。需要修行为就在 wrapper 里做，或升级固定提交并在本文件登记新 SHA。
- 综合时按只读源加入；上游若与本文件 SHA 不一致，构建脚本必须报错退出（见 `scripts/create_project.tcl` 的校验段）。
