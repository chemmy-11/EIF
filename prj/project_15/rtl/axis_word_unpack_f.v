//=============================================================================
// axis_word_unpack_f.v — 64-bit Aurora RX 字 → 8-bit 字节流（带 sop/eop 与反压）
//-----------------------------------------------------------------------------
// 派生自 prj13 D-fix 的 rtl/axis_word_unpack.v（cbfd3045），新增三件事：
//   1) 输出帧边界：m_sop / m_eop（原版只有 out_valid + o_frame_cnt，无法界定帧尾）；
//   2) 输出侧 valid/ready 反压（原版默认下游常吞）；
//   3) **按 tkeep 高位对齐规则裁掉无效 lane** —— 与 rtl/axis_word_pack.v 的
//      发送约定严格对称：末拍 N 个有效字节落在高位 lane（keep = 8'hFF << (8-N)），
//      且字内 bit 升序 = 流顺序，故第 1 个有效字节在 bit (8-N)*8。
//      （axis_word_pack.v:12-17 有 Aurora IP 源码实证；两边用同一约定才不会错位。）
//
// 速率：1 字节/拍。GE1 侧本身也是 1 字节/拍（125 MHz），故不是瓶颈；
//       Aurora 侧的高突发由前置 beat FIFO（relay3_beat_fifo）吸收。
//=============================================================================
`timescale 1ns / 1ps

module axis_word_unpack_f (
    input  wire        clk,
    input  wire        rst,          // 同步复位，高有效
    // 64-bit AXI4-Stream（Aurora RX，无 tready：由 FIFO 缓冲）
    input  wire [63:0] s_tdata,
    input  wire [7:0]  s_tkeep,
    input  wire        s_tlast,
    input  wire        s_tvalid,
    output wire        s_tready,
    // 8-bit 字节流
    output wire [7:0]  m_data,
    output wire        m_valid,
    output wire        m_sop,
    output wire        m_eop,
    input  wire        m_ready,
    // 观测
    output reg  [31:0] o_frames,
    output reg  [31:0] o_bytes,
    output reg  [15:0] o_bad_keep
);

    // tkeep 里 1 的个数（Aurora 末拍有效字节高位对齐、连续）
    function [3:0] popcount8;
        input [7:0] k;
        integer i;
        begin
            popcount8 = 4'd0;
            for (i = 0; i < 8; i = i + 1)
                if (k[i]) popcount8 = popcount8 + 4'd1;
        end
    endfunction

    reg [63:0] sh;          // 已右移对齐的字节移位寄存器
    reg [2:0]  cnt;         // 已输出字节数
    reg [2:0]  nlast;       // 本 beat 最后一个有效字节的下标
    reg        beat_last;   // 本 beat 是否帧尾
    reg        pend;        // 有字节待输出
    reg        sop_pend;    // 本 beat 的第一个字节是帧首
    reg        frame_active;

    wire [3:0] nb   = (popcount8(s_tkeep) == 4'd0) ? 4'd8 : popcount8(s_tkeep);
    wire [6:0] samt = {3'd0, (4'd8 - nb)} * 8;   // (8-nb)*8

    // 反压：正常情况下 pend=0 才能收新拍；**本拍正好输出最后一个字节**时可以
    // 同拍收下一拍 —— 否则字节流在两拍之间会出现 1 拍气泡，而 vendor MAC
    // （axis_gmii_tx）把帧内 tvalid 掉拍判为 underflow 并截断补零。
    // 2026-12-07 TB 实测：不这样改，GE1 TX 只发出 14+8 字节就被补零到 60。
    wire last_byte = pend & (cnt == nlast);
    assign s_tready = (~pend) | (last_byte & m_ready);
    assign m_valid  = pend;
    assign m_data   = sh[7:0];
    assign m_sop    = pend & sop_pend & (cnt == 3'd0);
    assign m_eop    = pend & beat_last & (cnt == nlast);

    always @(posedge clk) begin
        if (rst) begin
            sh <= 64'd0; cnt <= 3'd0; nlast <= 3'd7; beat_last <= 1'b0;
            pend <= 1'b0; sop_pend <= 1'b0; frame_active <= 1'b0;
            o_frames <= 32'd0; o_bytes <= 32'd0; o_bad_keep <= 16'd0;
        end
        else begin
            if (s_tvalid & s_tready) begin
                sh        <= s_tdata >> samt;
                cnt       <= 3'd0;
                nlast     <= nb[2:0] - 3'd1;
                beat_last <= s_tlast;
                pend      <= 1'b1;
                sop_pend  <= ~frame_active;
                frame_active <= ~s_tlast;
                if (s_tkeep == 8'h00) o_bad_keep <= o_bad_keep + 16'd1;
            end
            else if (m_valid & m_ready) begin
                if (cnt == nlast) begin
                    pend <= 1'b0;
                end
                else begin
                    sh  <= {8'd0, sh[63:8]};
                    cnt <= cnt + 3'd1;
                end
            end
            if (m_valid & m_ready) begin
                o_bytes <= o_bytes + 32'd1;
                if (m_eop) o_frames <= o_frames + 32'd1;
            end
        end
    end

endmodule
