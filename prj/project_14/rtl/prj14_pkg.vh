// =============================================================================
// prj14_pkg.vh — prj14 全局常量包
// -----------------------------------------------------------------------------
// 与 docs/contracts/prj14_internal_record_v1.md 逐字段对齐。
// 改这里必须同步改契约文件与 sw/refmodel/record_ref.py，并重出金向量。
//
// 引用方式：`include "prj14_pkg.vh"（include 目录由 scripts/create_project.tcl 设置）
// =============================================================================
`ifndef PRJ14_PKG_VH
`define PRJ14_PKG_VH

// ---- 光段记录（契约 §1 / §2）----
`define P14_MAGIC          16'hA5C3
`define P14_VERSION        8'h01
`define P14_TYPE_DATA      8'h00
`define P14_TYPE_HELLO     8'h01
`define P14_TYPE_CREDIT    8'h02
`define P14_TYPE_ACK       8'h03
`define P14_TYPE_BYE       8'h04
`define P14_HDR_LEN        16
`define P14_CRC_LEN        4
`define P14_MAX_PAYLOAD    2048
`define P14_HELLO_LEN      8
`define P14_RESERVED       16'h0000
// 字节常量：Verilog 不允许对字面常量做位选（`P14_MAGIC[7:0] 会报 syntax error），
// 所以把要按字节用的字段单独展开成宏。改值时两处一起改。
`define P14_MAGIC_L        8'hC3
`define P14_MAGIC_H        8'hA5
`define P14_RESERVED_L     8'h00
`define P14_RESERVED_H     8'h00

// ---- 帧槽（计划 §3.2）----
`define P14_SLOT_BYTES     2048     // 单槽 2 KiB
`define P14_SLOT_ADDR_W    11       // 2048 = 2^11
`define P14_SLOT_IDX_W     5        // 32 槽
`define P14_SLOT_NUM       32       // 每方向 32 槽

// ---- 记录序号/长度字段宽度 ----
`define P14_SEQ_W          32
`define P14_SESSION_W      32
`define P14_LEN_W          16

// ---- 角色（契约 §2 HELLO 能力字）----
`define P14_ROLE_A         1'b0
`define P14_ROLE_B         1'b1

// ---- 默认地址（冻结文档 §3.2；实际值由顶层参数覆盖）----
// 角色 A = PC1 侧（物理板 B）：10.10.0.11 / 02:00:00:00:0a:01
`define P14_A_BOARD_IP     32'h0A0A_000B
`define P14_A_PEER_IP      32'h0A0A_0002
`define P14_A_PC_IP        32'h0A0A_0001
`define P14_A_BOARD_MAC    48'h02_00_00_00_0A_01
`define P14_A_PEER_MAC     48'hA8_2B_DD_76_DF_A2
`define P14_A_PC_MAC       48'h08_3C_03_A0_26_96
`define P14_A_CONFIG_ID    16'h1401

// 角色 B = PC2 侧（物理板 A）：10.10.0.12 / 02:00:00:00:0b:01
`define P14_B_BOARD_IP     32'h0A0A_000C
`define P14_B_PEER_IP      32'h0A0A_0001
`define P14_B_PC_IP        32'h0A0A_0002
`define P14_B_BOARD_MAC    48'h02_00_00_00_0B_01
`define P14_B_PEER_MAC     48'h08_3C_03_A0_26_96
`define P14_B_PC_MAC       48'hA8_2B_DD_76_DF_A2
`define P14_B_CONFIG_ID    16'h1402

// ---- 业务端口与 MTU（冻结文档 §4）----
`define P14_UDP_PORT       16'd47001
`define P14_MTU            1500

// ---- 帧槽描述符（跨域 FIFO 载荷，契约 §7 的 {slot,len,seq,epoch}）----
// 宽度：slot 5 + len 12（0…2047，留 11 位够用，取 12 便于对齐）+ seq 32 + epoch 4
// 打包顺序（LSB 起）：slot[4:0], len[11:0], seq[31:0], epoch[3:0] => 53 位
`define P14_DESC_W         53

// ---- 统计计数器宽度（计划 §3.3：帧计数 ≥32 位，累计字节 64 位）----
`define P14_CNT_W          32
`define P14_BYTE_CNT_W     64

`endif // PRJ14_PKG_VH
