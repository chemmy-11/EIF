# prj17 · 中继板离线候选

本工程用于 PC2 连接的实物 A，逻辑 B / G2。PC1 本地构建，PC2 从 [EIF #28](https://github.com/chemmy-11/EIF/issues/28) 公布的固定 Release 取件。与 prj16 构建 `649d953fcd44f7889fc24ff25b0def9b3c056910` 配对。离线通过范围和未验证项以该版套件的 ACCEPTANCE.md 为准。**本轮不连接板卡。**

## 设计依据

* 以 EIF `9dc12146ef37a2c59b617f899736691021096d2b` 为基线。三光口连接、四个 XCI 和引脚源于 [PC2 r2](https://github.com/chemmy-11/EIF/pull/29) 的 `a07fc99274b2e7b1de1c094076f80f55a774bb29`。原分支的反斜杠路径已规范成 Git 目录。生成的 MicroBlaze 工作区、原二进制和发布脚本未用作构建输入。三路共享逻辑、以太网 MAC 和重封装由同一 EIF 提交的 prj15 提供。
* S0-v2-rc1 / S0C1 候选为 [e8c38b48](https://github.com/chemmy-11/GSnFPipe-FPGA-PP/commit/e8c38b4812712789a7d74bd81fc0cf5d81fd9513)，GPP2 冻结包为 `110265b335030fcbd3c9574a1f551858b16c9f6d`。光口只承载 IPv4，有效字节按低位到高位排列，尾拍采用高位连续 TKEEP。BWD_32KiB 为 3 / 29 / 35088，BWD_64KiB 为 4 / 58 / 70176。三个数字分别为 transfer_id、DATA 帧数及 IPv4 DATA 字节数。另为 META 预约一整槽。
* 从 prj16 派生帧槽、DDR 双引擎、命令邮箱、G2、控制寄存器和 MicroBlaze 解析器。以相同的 UART 字节流进行配对，PC1 驱动不改。ARM 绑定单任务的控制 run、transfer_id、片数、字节和策略。PL 为每次 ARM 增加 epoch，DDR 描述符保留 epoch、transfer_id、片号、帧长和 META 类别，槽号由环指针标识。控制 run 与冻结 GPP2 包内原有试次标识分开记账。入站目标包的应用层 CRC 由源端和目的软件验，反向 MAC 收取的 80 B ACK 在 PL 校验 GPP2 CRC。
* SFPA 入口、物理 DDR、SFPC 出口各 128 × 2048 B，两个反向段也各有独立帧池。最多一个合法 Tensor 在途。64 KiB 冻结包 59 槽，入场字节预算 71676 B，出口可完整驻留整个任务。普通 Aurora RX 无 TREADY，超过容量只能拒收并置错。SFPC 只通 GE1。STATUS OUT 报告出口可用槽和字节，扣除尚在 L2 传输的启动帧。峰值为上电以来实测峰值。硬溢出时保留错误和诊断现场，中止试次，不把清空后的异常流量当作成功。
* 所有 DDR AXI 写入在 B 成功后发布，错误响应禁止继续发新帧。发送只在 SFPB 域启动。SnF 的 DATA 要求所有目标 DATA 已写完，E2E 允许边写边发。OPEN META 仅放 META。一次 OPEN DATA 可持续发多帧，预算为数据拍数加 66 个 tick。已起帧保持至最后一次有效握手，越窗记录错误。末拍回执返回 UI 域后队头才移动。RESET_RUN 等待已交付的包经外部 L2 和 GE1 排空，破损的环路可能导致超时，应保留日志并停止试次。
* 100 MHz 的 MicroBlaze 使用 64 KiB 本地存储、UARTLite 115200 8N1 和 AXI-Lite。命令参数冻结后以四相握手提交，串行化每个变更。PL 在 B 域记录应用 tick，时钟 156250000 Hz，窗口为 1 到 20000 ms。RECEIVED 在提交前，APPLIED 在该次完成返回后。重试最近一次字节完全相同的变更重放两条回执，不重写寄存器。失败试次先关闭门、复位并换新 run。若 PL 或 USB 超时，不可推断变更未发生。历史上限 512 个试次。

## 板级核对与下一轮

| 接口 | 连接与复核 |
| --- | --- |
| 目标 | 物理 A / B-G2，Device DNA 40020001012967C54470E105。逻辑 A/G1 的 40020001011829680590E285 属于另一板。 |
| SFPA | X1Y11，接 PC1 板 SFPA，L1。 |
| SFPB 与 SFPC | X1Y9 与 X1Y10，在 PC2 板以外部双工光纤互连，L2。三核 10 Gb/s，共用 T6/T5 156.25 MHz 及 QPLL，各自 TXOUTCLK 分频。 |
| GE1 | PC2 NIC A8:2B:DD:76:DF:A2，10.10.0.2/24。静态邻居 10.10.0.1、10.10.0.12 均指向 02:00:00:00:0B:01。UDP 47001，无 VLAN，MTU 1500。 |
| 串口 | CH340 接 PC1，两路 COM 独立。等 DDR 校准和链路就绪，再用 PING 核对 B/G2。UART RX AE33 在 DDR BITSLICE 校准期不可用。 |
| PHY | YT8531，GE1 RGMII 125 MHz，外部输入 2.800 到 3.400 ns，输出 0.750 到 3.100 ns，IDELAY 1150 ps，时钟根 X2Y4。沿用同端口的 A-S0 条件预算。板上速度、真实 PHY 延迟、链路余量需 R6 测。 |

下一轮得到上板授权后，在 PC2 仅连接目标 KU060，检查 SHA-256 和 Device DNA。位流未预置应用，使用同包 ELF 独立下载。先由 Vivado 校验 DNA 和配置 bit/LTX，再确认 DDR ILA 的校准位为 1，最后用 XSCT 选择唯一可调试应用核并下载。MMI 中 MIG 内部校准核不是应用下载目标。若可见多个目标则停止。下面命令以解压目录为当前目录，工具需在各自 2023.1 环境内运行。

~~~powershell
vivado -mode batch -source scripts/program_board.tcl -tclargs hw/relay17_top.bit hw/relay17_top.ltx
# 必须确认上一步 DNA 与 DDR 校准后，再单独执行下一条
xsct scripts/load_firmware.tcl fw/prj17_s0c1.elf
~~~

PC1 从 pc/ports.example.json 另存 ports.local.json 后填写两个实测 COM。使用随包 pyserial 3.5 和 pc/dual_uart.py，按实际板号探测。先 A-S0 常开冒烟，再 A-S1 容量、驻留和两段转发，再 A-S2 分窗、背压和带载计时。A-S3 以 [#47](https://github.com/chemmy-11/GSnFPipe-FPGA-PP/issues/47) 会签和 [#33](https://github.com/chemmy-11/GSnFPipe-FPGA-PP/issues/33) 发送端准入为条件。先让 META 通过两段光路并收到真实 ACK，再进行 DATA。无 DATA ACK 时须证明发送端能发齐 58 片且 RTO 覆盖合法等待。离线注入不替代这些证据。

## 复跑

从固定 Tag 在短 ASCII 路径 checkout 完整 EIF。工作目录为 prj/project_17。需要 Vivado 和 Vitis 2023.1、Python 3.11+、Git 及含两个冻结对象的交付仓。脚本默认工具在 D:/Xilinx，编译和仿真串行执行。hidden.py 在 Windows 建立私有非交互桌面，子进程不在使用者桌面显示终端。IP 生成会重建 out/vivado 和 MIG 例程。请在新 checkout 运行。

~~~powershell
$env:PYTHONUTF8='1'
$env:EIF_TEMP='D:/r17c/tmp'
$py=(Get-Command python.exe).Source
$q=(Get-Location).Path
$pair='D:/kits/prj16_pc1_as3_offline_20261212.zip'
& $py scripts/hidden.py generate_ip
& $py scripts/hidden.py create_control
& $py scripts/hidden.py build
& $py scripts/hidden.py bsp D:/Xilinx/Vitis/2023.1/bin/xsct.bat "$q/scripts/export_bsp.tcl" "$q/out/routed/relay17_top.xsa" "$q/out/bsp"
& $py scripts/hidden.py fw $py "$q/fw/build_firmware.py"
& $py sim/prepare.py --vectors-repo D:/GSnFPipe-FPGA-PP
& $py scripts/hidden.py fw_replay $py "$q/sim/test_firmware.py"
& $py scripts/hidden.py fast $py "$q/sim/run_fast.py"
& $py scripts/hidden.py ack_extra $py "$q/sim/ack_extra.py" --vectors-repo D:/GSnFPipe-FPGA-PP
& $py scripts/hidden.py banks $py "$q/sim/test_banks.py"
& $py scripts/hidden.py fw_rtl $py "$q/sim/test_firmware.py" --apply-rtl
& $py scripts/hidden.py mig $py "$q/sim/run_mig.py"
& $py scripts/hidden.py gt $py "$q/sim/run_aurora.py"
& $py sim/audit_frames.py > out/frame_audit.json
& $py sim/test_dual_uart.py --log out/dual_uart.jsonl > out/dual_uart_results.json
& $py sim/audit_effective_xci.py $pair > out/xci_check.json
& $py scripts/hidden.py pair_check $py "$q/sim/test_pair.py" $pair
# Read the pinned wheel only after verifying every file in the source kit.
& $py sim/verify_pair_zip.py $pair > out/pc1_clean.log
$v='D:/Xilinx/Vivado/2023.1'
$env:PATH="$v/lib/win64.o;$v/bin/unwrapped/win64.o;$env:PATH"
$env:TCL_LIBRARY="$v/tps/tcl/tcl8.5"
& $py scripts/hidden.py loaders "$v/bin/unwrapped/win64.o/tclsh85t.exe" "$q/sim/test_loaders.tcl"
& $py scripts/audit_routed.py
& $py scripts/audit_offline.py
~~~

`sim/run_mig.py` 从本次生成的官方例程读取 VHDL、Verilog 和库清单，替换例程流量源，接入生产队列、G2、AXI 接口和 JEDEC 器件模型。AXI 负向测试单用行为存储器。GT 模型、MIG 数据通路和双 UART 回放分别保留证据，未进行整板电气仿真。双串口测试中 B 端复用实际 RTL 输出字，A 端用生产解析器加寄存器替身。程序波特率实测、载荷下时延和上板都留 R6/S6。

## 取件与证据

PowerShell 7 和 Python 3.11 以上版本。以 Release 中 PICKUP.md 给出的 ZIP SHA-256 验证下载，再解压。kit 内的脚本可复验两包。执行位置为解压后的 kit 根目录。

~~~powershell
python scripts/check_delivery.py ../prj17_pc2_r3_20261212_kit.zip --sha256 $kitSHA
python scripts/check_delivery.py ../prj17_pc2_r3_20261212_evidence.zip --type evidence --sha256 $evidenceSHA
~~~

kit 内有独立 bit/LTX、含同一 bit 的 XSA、MMI、单独下载的应用 ELF、BSP、五组探针、驱动和报告。evidence 内有同次布线 DCP、实际 XCI、例程仿真命令、各次原始结果与波形。诊断记录只用于解释修复过程。应用逻辑的运行时基准是当前硬件报告。verify_pair_zip.py 在核验整个 PC1 套件后提取同版 pyserial 轮包。重打包须先审阅报告、保存 out/ACCEPTANCE.md，使用本次 build.console.log 的 PRJ17_SOURCE_SHA。构建时应从固定源码提交启动，再切换到对应交付提交执行复验和打包。RTL、IP、XDC、固件、实现脚本必须无变化。

~~~powershell
$build = ((Select-String -Path out/build.console.log -Pattern '^PRJ17_SOURCE_SHA=').Line -split '=')[1]
python scripts/package.py --build $build --label prj17_pc2_r3_20261212 --release out/release
& $py scripts/hidden.py r5 $py "$q/scripts/rehearse.py" "$q/out/release"
~~~

## ILA 探针

各列内信号按高位到低位排列。实际探针名称和展开位以同包 LTX 为准。低电平常量可能被拆成常量网。按时钟域独立触发，跨域关联用命令号、帧计数和包标识。DDR 校准先看 ddr_ila 的 probe0[7]。

| 核及域 | probe0[7:0] | probe1[63:0] | probe2[31:0] | probe3[7:0] | probe4[63:0] |
| --- | --- | --- | --- | --- | --- |
| gate_ila / clk_b | B lane、channel、soft、hard、fault4、TX ready、last、valid | PL tick | 剩余 tick | B TX keep | B TX data |
| ddr_ila / ui_clk | 校准、AW valid、AW ready、W valid、W ready、B valid、AR valid、R valid | committed、retired | AWADDR | DDR 占用 | 26 位零、fault1、BRESP、RRESP、RLAST、ARADDR |
| l1_ila / clk_a | A lane、channel、soft、hard、RX valid、last、fault0、reset | A 返向 ACK、A 拒绝 | RX keep 低 8 位 | 入口占用 | A RX data |
| l2_ila / clk_c | C lane、channel、soft、hard、RX valid、last、fault2、reset | C 接收、C 拒绝 | C 返向 ACK | 出口占用 | C RX data |
| ge_ila / clk_mac | DV、RX_ER、EN、TX_ER、fault5、fault3、2 位零 | 48 位零、RX、TX | 已发帧数 | GMII TX | 零 |

## 实现复核

300 MHz 入口按 8 组各 16 槽独立缓存。读取地址、RAM、输出和选择分级流水。队列锁存入口描述符后分拍检查授权，读回也先寄存再写入跨时钟暂存区。每次全量顶层综合后，检查实际 RAM 实例覆盖 0 到 7 组，再开始布局。检查 out/memory_map.rpt 和 build.console.log 的 PRJ17_BANKS。未降低 UI 时钟，未增加本工程的假路径。关于深 RAM 分解和工程模式增量综合，见 [UG949 2023.1](https://docs.amd.com/r/2023.1-English/ug949-vivado-design-methodology/Decomposing-Deeper-Memory-Configurations-for-Balanced-Power-and-Clock-Frequency) 和 [UG901 2023.1](https://docs.amd.com/r/2023.1-English/ug901-vivado-synthesis/Setting-Up-Incremental-Synthesis-in-Project-Mode)。

## 资料

引脚见 xdc/relay17_board.xdc 中每组来源和 KU_IO.xdc，三口共享逻辑对照 [A-S0 原件](https://github.com/chemmy-11/GSnFPipe-FPGA-PP/blob/43fd68b2b4af0d584bdb14000062e165ba7421ba/acceptance/A_S0_dualboard.md)。[PG074 接收](https://docs.amd.com/r/en-US/pg074-aurora-64b66b/Receiving-Data) 和 [发送](https://docs.amd.com/r/en-US/pg074-aurora-64b66b/Transmitting-Data) 为在线 v13 语义参考，实际接口按 2023.1 生成的三路核和仿真核验。DDR 使用 [PG150](https://docs.amd.com/r/en-US/pg150-ultrascale-memory-ip/AXI4-Slave-Interface-Parameters) 的 UI/AXI 口和实际 ddr4_0 512 位 AXI、64 位物理接口。异步 FIFO 的写域同步复位和忙期屏蔽见 [UG974 2023.1](https://docs.amd.com/r/2023.1-English/ug974-vivado-ultrascale-libraries/XPM_FIFO_ASYNC)，计数器单步跨域见 [XPM_CDC_GRAY](https://docs.amd.com/r/2023.1-English/ug974-vivado-ultrascale-libraries/XPM_CDC_GRAY)。XSA 嵌入位流按 [UG835](https://docs.amd.com/r/2023.1-English/ug835-vivado-tcl-commands/write_hw_platform) 逐字节核验。

