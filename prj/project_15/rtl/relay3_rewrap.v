//=============================================================================
// relay3_rewrap.v — 给 IPv4 包加 14 B 以太网头（prj15 v2.0 中继出口）
//-----------------------------------------------------------------------------
// 与 prj13 D-fix 的 rtl/p2/eth_rewrap.v 同一语义（只换 14 B 头、IP 包逐字节
// 不动），但把"补到最小帧长"交给 MAC TX（vendor axis_gmii_tx 的
// ENABLE_PADDING=1 会补到 64 B 含 FCS），故本模块不需要 i_pkt_len，
// 接口更窄、少一条跨域依赖。prj13 的 eth_rewrap.v 原样留在 rtl/p2/ 里
// 作为对照实现与仿真参考，不进本次综合。
//
// 输出全部为组合（m_* 由 st 与 s_* 直接给出），避免寄存一拍造成的
// AXIS 协议错位（tvalid 与 tdata 必须同拍）。
//=============================================================================
`timescale 1ns / 1ps

module relay3_rewrap #(
    parameter [47:0] SRC_MAC = 48'h02_00_00_00_0B_01,
    parameter [47:0] DST_MAC = 48'hA8_2B_DD_76_DF_A2
) (
    input  wire        clk,
    input  wire        rst_n,

    input  wire        s_valid,
    output wire        s_ready,
    input  wire [7:0]  s_data,
    input  wire        s_sop,
    input  wire        s_eop,

    output wire        m_valid,
    output wire [7:0]  m_data,
    output wire        m_sop,
    output wire        m_eop,
    input  wire        m_ready
);

    localparam [1:0] ST_IDLE  = 2'd0,
                     ST_HDR   = 2'd1,
                     ST_FIRST = 2'd2,
                     ST_PASS  = 2'd3;

    reg [1:0] st;
    reg [3:0] hcnt;
    reg [7:0] first_byte;
    reg       first_eop;

    wire [111:0] hdr = {DST_MAC, SRC_MAC, 16'h0800};

    // ST_PASS 是直通态：上游字节的握手必须跟着 m_ready 走，否则上游会一直
    // 举着同一拍（s_ready 恒 0），而本模块每拍都把该字节再发一次 → 线上无限
    // 重复同一字节（2026-12-07 TB 实测：GE1 TX 连续 2048 拍 tx_en 不落）。
    assign s_ready = (st == ST_IDLE) ? 1'b1 :
                     (st == ST_PASS) ? m_ready : 1'b0;

    assign m_valid = (st == ST_HDR)   ? 1'b1 :
                     (st == ST_FIRST) ? 1'b1 :
                     (st == ST_PASS)  ? s_valid : 1'b0;
    assign m_data  = (st == ST_HDR)   ? hdr[(4'd13 - hcnt) * 8 +: 8] :
                     (st == ST_FIRST) ? first_byte :
                     (st == ST_PASS)  ? s_data : 8'd0;
    assign m_sop   = (st == ST_HDR);
    assign m_eop   = (st == ST_FIRST) ? first_eop :
                     (st == ST_PASS)  ? s_eop : 1'b0;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st         <= ST_IDLE;
            hcnt       <= 4'd0;
            first_byte <= 8'd0;
            first_eop  <= 1'b0;
        end
        else begin
            case (st)
                ST_IDLE: begin
                    if (s_valid) begin
                        first_byte <= s_data;
                        first_eop  <= s_eop;
                        hcnt       <= 4'd0;
                        st         <= ST_HDR;
                    end
                end
                ST_HDR: begin
                    if (m_ready) begin
                        if (hcnt == 4'd13) st <= ST_FIRST;
                        else               hcnt <= hcnt + 4'd1;
                    end
                end
                ST_FIRST: begin
                    if (m_ready) st <= first_eop ? ST_IDLE : ST_PASS;
                end
                ST_PASS: begin
                    if (s_valid & m_ready & s_eop) st <= ST_IDLE;
                end
                default: st <= ST_IDLE;
            endcase
        end
    end

endmodule
