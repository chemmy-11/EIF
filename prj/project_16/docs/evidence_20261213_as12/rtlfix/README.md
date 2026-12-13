# PC2 rtlfix 交付件（r4 输入依据）

来源：PC2 于 12-13 11:47 经 team-link 交付全文，PC1 落盘后**按 SHA-256 逐字节校验通过**。
编译方式：
- 原模块 `xvlog rx_ipv4.sv tb_rx_ipv4.sv`
- 修复件 `xvlog -d FIXED rx_ipv4_fixed.sv tb_rx_ipv4.sv`

| 文件 | 字节 | SHA-256 |
| --- | ---: | --- |
| rx_ipv4.sv（原件基线，与 r3 源码同件） | 3090 | fef3ba38602e17cf2cd0674cb6fbf5ef5fde3b174b09bb6b348962e9da26b47 |
| rx_ipv4_fixed.sv（修复 v2，SOP 复位） | 3835 | 910f72cf4945e124d3fb9bfdeb2e00d2ffee941877566c45136585951ac5ea98 |
| tb_rx_ipv4.sv（T1–T4，`ifdef FIXED` 切换期望） | 4458 | 1e77ab168f69f553551f5635639e1690362866bfbfad5bea81ac6db1400b0919 |

## 复跑结果

| 用例 | 原件 | 修复 v2 |
| --- | --- | --- |
| T1 干净 252 B 帧 | PASS | PASS |
| T2 杂散拍后 | PASS 但 accepts+0（复现 D5） | PASS，accepts+1（D5 消失） |
| T3 TLAST 自愈 | PASS | PASS |
| T4 背靠背无间隙 | PASS | PASS |

两次均 `TB_RX_IPV4: PASS`；原件 rejected=1、修复件 rejected=0。

> T4 在原件上也 PASS（TLAST 分支本就复位状态），故 T4 是**不回归证据**，
> 不是修复必要性证据；区分点是 T2。

## 落盘注意

文件名与模块名都保持 `rx_ipv4`，只替换内容；不要作为新模块加入 fileset，
否则 `relay17_top` 里三个实例会出现双定义。
