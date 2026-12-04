// =============================================================================
// frame_slot_ram.v — 帧槽存储（每槽 256 × 64 bit = 2 KiB，共 32 槽）
// -----------------------------------------------------------------------------
// 计划 §3.2：每板入口/出口各 32 × 2 KiB 帧槽，数据 RAM 合计 128 KiB。
// 槽内按 64 位字存储，GMII 侧做 8↔64 位转换（计划原文要求 64 位存储字）。
//
// 结构
//   · 一个端口写、一个端口读（真双口 BRAM，读写不同槽互不阻塞）
//   · 地址 = {slot, word_addr}，slot 5 位、word_addr 8 位
//   · 读口寄存输出，`rd_valid` 与 `rd_data` 同拍寄存（同一级流水）
//
// 读时序契约（2026-12-03 由 sim/tb_sram_probe.v 逐沿实测，不是按文档推断）
//   设上升沿 N 采样到 rd_en=1 且 (rd_slot,rd_addr)=A：
//     · 沿 N 之后（后冲沿/NBA 之后）rd_data 即为 mem[A]，rd_valid=1
//     · 连续每拍 rd_en=1、地址每拍递增时，rd_data 每拍产出一个字（满吞吐）
//     · rd_en=0 的沿上 rd_data / rd_valid 保持不变（不是清零）
//   实测轨迹（地址 0..3 分别写入 0101…/0202…/0303…/0404…）：
//     NEG rd_addr=0 → POS q=0101… → NEG rd_addr=1 → POS q=0202… → … → q=0404…
//   ⇒ 调用方必须在**采样沿之后**（下一个下降沿，或后冲沿上）取 rd_data，
//     在采样沿当拍的活跃区读到的仍是上一拍的值（旧测试台就是踩这个）。
//
// 为什么单独成模块
//   入口侧（GMII 收帧）与光段发送侧（record_tx）跑在不同时钟域，
//   出口侧（record_rx 写）与 MAC 发送侧同理。把存储抽出来，跨域只搬描述符，
//   不搬数据；这也让「32 槽是否够」在阶段 3 可以只改参数验证。
// =============================================================================
`default_nettype none

`include "prj14_pkg.vh"

module frame_slot_ram #(
    parameter integer SLOT_NUM    = `P14_SLOT_NUM,        // 32
    parameter integer WORD_ADDR_W = 8,                    // 256 字/槽
    parameter integer SLOT_IDX_W  = `P14_SLOT_IDX_W       // 5
) (
    input  wire                       clk_wr,             // 写侧时钟
    input  wire                       clk_rd,             // 读侧时钟
    input  wire                       wr_en,
    input  wire [SLOT_IDX_W-1:0]      wr_slot,
    input  wire [WORD_ADDR_W-1:0]     wr_addr,
    input  wire [63:0]                wr_data,
    input  wire                       rd_en,
    input  wire [SLOT_IDX_W-1:0]      rd_slot,
    input  wire [WORD_ADDR_W-1:0]     rd_addr,
    output reg  [63:0]                rd_data,
    output reg                        rd_valid            // 与 rd_data 同拍寄存
);

    localparam integer DEPTH = SLOT_NUM * (1 << WORD_ADDR_W);

    (* ram_style = "block" *) reg [63:0] mem [0:DEPTH-1];

    wire [WORD_ADDR_W-1:0] wr_off = wr_addr;
    wire [WORD_ADDR_W-1:0] rd_off = rd_addr;

    // 写口
    always @(posedge clk_wr) begin
        if (wr_en) begin
            mem[{wr_slot, wr_off}] <= wr_data;
        end
    end

    // 读口（寄存输出，1 拍延迟；rd_valid 与 rd_data 同拍）
    always @(posedge clk_rd) begin
        rd_valid <= rd_en;
        if (rd_en) begin
            rd_data <= mem[{rd_slot, rd_off}];
        end
    end

endmodule

`default_nettype wire
