// =============================================================================
// relay17_snapshot_xfer.v -- 周期快照跨域传输（多 bit 计数/状态的安全跨域）
// -----------------------------------------------------------------------------
// 用途：把某域的一组计数/状态（W 位宽）周期性快照到控制域。多 bit 直接打拍是
// 不合法的（AGENTS.md §五「CDC 只有三种合法形式」），故用 XPM 4 相握手
// (xpm_cdc_handshake)：源侧先在本地锁存整组数据再发请求，目的侧在 req 沿整体
// 取样 —— 一次传输内数据不会撕裂。
// 周期由 PERIOD 决定（默认 4096 源时钟周期；控制面读取的是"最多 N 周期旧"的快照）。
// =============================================================================
`timescale 1ns / 1ps

module relay17_snapshot_xfer #(
    parameter integer W      = 128,
    parameter integer PERIOD = 4096
) (
    input  wire          src_clk,
    input  wire          src_rst,      // 高有效
    input  wire [W-1:0]  src_data,

    input  wire          dest_clk,
    input  wire          dest_rst,     // 高有效
    output reg  [W-1:0]  dest_data,
    output reg  [31:0]   dest_updates
);

    reg [31:0]   div_cnt;
    reg [W-1:0]  snap;
    reg          send;
    wire         rcv;

    wire [W-1:0] dest_out;
    wire         dest_req;

    always @(posedge src_clk) begin
        if (src_rst) begin
            div_cnt <= 32'd0;
            snap    <= {W{1'b0}};
            send    <= 1'b0;
        end else begin
            if (rcv) send <= 1'b0;
            if (div_cnt == (PERIOD - 1)) begin
                div_cnt <= 32'd0;
                if (!send) begin
                    snap <= src_data;      // 先锁存，后发请求（同拍）
                    send <= 1'b1;
                end
            end else begin
                div_cnt <= div_cnt + 32'd1;
            end
        end
    end

    wire         dest_ack_unused;

    xpm_cdc_handshake #(
        .DEST_EXT_HSK   (0),
        .DEST_SYNC_FF   (4),
        .INIT_SYNC_FF   (1),
        .SIM_ASSERT_CHK (0),
        .SRC_SYNC_FF    (4),
        .WIDTH          (W)
    ) u_hs (
        .src_clk  (src_clk),
        .src_in   (snap),
        .src_send (send),
        .src_rcv  (rcv),
        .dest_clk (dest_clk),
        .dest_req (dest_req),
        .dest_ack (dest_ack_unused),
        .dest_out (dest_out)
    );

    always @(posedge dest_clk) begin
        if (dest_rst) begin
            dest_data    <= {W{1'b0}};
            dest_updates <= 32'd0;
        end else if (dest_req) begin
            dest_data    <= dest_out;
            dest_updates <= dest_updates + 32'd1;
        end
    end

endmodule
