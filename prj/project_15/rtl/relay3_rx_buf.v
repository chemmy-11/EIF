//=============================================================================
// relay3_rx_buf.v — GE1 RX 整帧乒乓缓冲（prj15 v2.0 中继）
//-----------------------------------------------------------------------------
// 为什么需要它：vendor axis_gmii_rx 的 AXIS 输出**没有 tready**（见
// rtl/relay3_mac.v 文件头），而下游 ipv4_packet_extract 是 store-and-forward，
// 判决期间 s_ready=0。直接相连会在 extract 忙时丢字节、把帧边界冲掉。
// 故此处先用 2×2048 B 乒乓缓冲把整帧收下来，再按整帧交给 extract。
//
// 语义
//   · 写侧：帧首若目标 buffer 仍被读侧占用 → 整帧丢弃（drop 计数），仍 drain 到 eop；
//   · 读侧：只在 buffer 完整时开始读出，逐字节给 m_valid/m_ready 握手；
//   · 坏帧（axis_gmii_rx 的 tuser=1，含 FCS 错）带 bad 标记送出，由上层丢弃并计数。
//
// 单时钟域（clk_mac），**全部状态在一个 always 块里**（写侧与读侧共用
// full/len/bad 标志，拆两个 always 会变成多驱动）。存储用寄存器阵列（4 KB）。
//=============================================================================
`timescale 1ns / 1ps

module relay3_rx_buf #(
    parameter integer DEPTH = 2048
) (
    input  wire        clk,
    input  wire        rst_n,

    // ---- 写侧：来自 MAC RX ----
    input  wire        s_valid,
    input  wire [7:0]  s_data,
    input  wire        s_sop,
    input  wire        s_eop,
    input  wire        s_bad,

    // ---- 读侧：交给 ipv4_packet_extract ----
    output wire        m_valid,
    output wire [7:0]  m_data,
    output wire        m_sop,
    output wire        m_eop,
    output wire        m_bad,
    input  wire        m_ready,

    // ---- 观测 ----
    output reg  [31:0] o_frames,        // 成功入缓冲的帧数
    output reg  [31:0] o_drop_frames,   // 因双缓冲占满丢弃的帧数
    output reg  [31:0] o_bytes
);

    reg [7:0] mem [0:2*DEPTH-1];

    reg        full0, full1;
    reg [11:0] len0, len1;
    reg        bad0, bad1;

    reg        wp;
    reg [11:0] wcnt;
    reg        wdrop;

    reg        rp;
    reg        rbusy;
    reg [11:0] rcnt;

    wire       wfull_sel = wp ? full1 : full0;
    wire       wovf      = (wcnt == (DEPTH - 1));      // 超过缓冲深度也按丢弃处理
    wire       start     = s_valid & s_sop;
    wire       drop_now  = start ? (wfull_sel | wovf) : (wdrop | wovf);
    wire       wren      = s_valid & ~drop_now;

    wire       rfull_sel = rp ? full1 : full0;
    wire [11:0] rlen_sel = rp ? len1 : len0;
    wire       rbad_sel  = rp ? bad1 : bad0;
    wire       rlast     = (rcnt == (rlen_sel - 12'd1));

    assign m_valid = rbusy;
    assign m_data  = mem[rp*DEPTH + rcnt];
    assign m_sop   = rbusy & (rcnt == 12'd0);
    assign m_eop   = rbusy & rlast;
    assign m_bad   = rbad_sel;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            full0 <= 1'b0; full1 <= 1'b0;
            len0 <= 12'd0; len1 <= 12'd0;
            bad0 <= 1'b0; bad1 <= 1'b0;
            wp <= 1'b0; wcnt <= 12'd0; wdrop <= 1'b0;
            rp <= 1'b0; rbusy <= 1'b0; rcnt <= 12'd0;
            o_frames <= 32'd0; o_drop_frames <= 32'd0; o_bytes <= 32'd0;
        end
        else begin
            // ---------------- 写侧 ----------------
            if (s_valid) begin
                if (start) begin
                    wdrop <= wfull_sel | wovf;
                    if (wfull_sel | wovf) o_drop_frames <= o_drop_frames + 32'd1;
                end
                if (wren) begin
                    mem[wp*DEPTH + wcnt] <= s_data;
                    wcnt    <= wcnt + 12'd1;
                    o_bytes <= o_bytes + 32'd1;
                end
                if (s_eop) begin
                    if (!drop_now) begin
                        if (wp) begin
                            len1 <= wcnt + 12'd1; bad1 <= s_bad; full1 <= 1'b1;
                        end
                        else begin
                            len0 <= wcnt + 12'd1; bad0 <= s_bad; full0 <= 1'b1;
                        end
                        o_frames <= o_frames + 32'd1;
                        wp       <= ~wp;
                    end
                    wcnt  <= 12'd0;
                    wdrop <= 1'b0;
                end
            end

            // ---------------- 读侧 ----------------
            if (!rbusy) begin
                if (rfull_sel) begin
                    rbusy <= 1'b1;
                    rcnt  <= 12'd0;
                end
            end
            else if (m_ready) begin
                if (rlast) begin
                    rbusy <= 1'b0;
                    rcnt  <= 12'd0;
                    if (rp) full1 <= 1'b0;
                    else    full0 <= 1'b0;
                    rp <= ~rp;
                end
                else begin
                    rcnt <= rcnt + 12'd1;
                end
            end
        end
    end

endmodule
