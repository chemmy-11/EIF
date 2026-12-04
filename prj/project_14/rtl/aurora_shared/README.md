# Aurora 共享逻辑来源（rtl/aurora_shared/）

本目录的 7 个文件**不是**本工程设计，是从已签收工程 `prj/project_13/rtl/shared_logic/`
逐字节拷来的 **AMD 生成的 example-design 支撑逻辑**，属于 Aurora 64B/66B IP 的一部分。

## 为什么需要它们

阶段 1 冻结文档写的是「`SupportLevel=0`（共享逻辑在核内），**不需要** prj13 的
`rtl/shared_logic/*.v`」。**这条是错的。** 2026-12-04 生成 IP 后拿到的 stub 证明
恰恰相反：

```
aurora_64b66b_0 your_instance_name (
  .refclk1_in(refclk1_in),
  .user_clk(user_clk),          // ← input！共享逻辑不在核内时由外部提供
  .sync_clk(sync_clk),          // ← input！
  .gt_qpllclk_quad1_in(...),    // ← GT 公共/QPLL 握手脚暴露到端口
  .gt_to_common_qpllreset_out(...),
  .bufg_gt_clr_out(...),
  ...
```

`user_clk`/`sync_clk` 是**输入**、且暴露了 QPLL 与 BUFG_GT 的握手信号，这是
「共享逻辑在示例设计里」的形态。对应地 `aurora_64b66b_0_support.v` 里实例化了
`aurora_64b66b_0_CLOCK_MODULE`、`_SUPPORT_RESET_LOGIC`、`_gt_common_wrapper`、
`IBUFDS_GTE3` 与 IP 本体。

⇒ 顶层要实例化的是 **`aurora_64b66b_0_support`**（单 lane 自包含版），而不是直接
实例化 IP。`_support_ext` 那个变体带 QPLL 级联脚，prj13 用了它是因为它有两个
Aurora 通道共享 QPLL；prj14 只有一个通道，用 `_support` 接线更少。

## 文件清单与依赖闭合性

| 文件 | 字节 | 作用 |
|---|---:|---|
| `aurora_64b66b_0_support.v` | 20243 | 顶层支撑，实例化 IP + 下面四个 |
| `aurora_64b66b_0_clock_module.v` | 5098 | `user_clk`/`sync_clk` 生成（BUFG_GT + MMCM） |
| `aurora_64b66b_0_support_reset_logic.v` | 11411 | 复位状态机 |
| `aurora_64b66b_0_gt_common_wrapper.v` | 4364 | GT 公共逻辑包装 |
| `aurora_64b66b_0_gt_gthe3_common_wrapper.v` | 19941 | GTHE3 common 包装 |
| `gtwizard_ultrascale_v1_7_gthe3_common.v` | 37351 | GT Wizard 的 common 原语封装 |
| `aurora_64b66b_0_ultrascale_tx_userclk.v` | 6784 | TX user clock（BUFG_GT） |

依赖闭合性用 `_support.v` 的实例化清单核对过：
`aurora_64b66b_0`（IP 本体）、`aurora_64b66b_0_CLOCK_MODULE`、
`aurora_64b66b_0_gt_common_wrapper`、`aurora_64b66b_0_SUPPORT_RESET_LOGIC`、
`IBUFDS_GTE3`（原语）。前四个都在上表里 ✓。

## 版本一致性

这些文件与 IP 的 **rev 13** 对应。依据：`ip/aurora_64b66b_0/aurora_64b66b_0.xci`
与 prj13 的同名文件**逐字节相同**（SHA-256 `53884B7B…4B460D2`，阶段 1 已记），
所以 prj13 的支撑逻辑与 prj14 的 IP 修订号一致。

## 编码

这些文件是 **GBK** 编码（中文注释）。Verilog 关键字全是 ASCII，所以编译不受影响；
但**不要**用 UTF-8 读写它们做编辑，否则会把注释字节改坏。要改就跑
`[IO.File]::WriteAllBytes` 原样复制。
