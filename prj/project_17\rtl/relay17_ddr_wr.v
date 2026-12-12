// =============================================================================
// relay17_ddr_wr.v -- SFPA 入口帧写 DDR 槽
// -----------------------------------------------------------------------------
// 域：ui_clk（MIG AXI 时钟域）。
// 数据源：user_clk_a 的 64-bit AXI4-Stream 经 xpm_fifo_async 跨到本域。
//
// 设计要点（每条都有本仓实证依据）：
//  · MIG 本实例 AXI 为 512-bit / 32-bit 地址 / ID=4 / narrow_burst=false
//    （2023.1 生成模板 ddr4_0.veo 实测端口）。
//  · AXI4 跨 4 KB 边界在 prj4 实测错帧（mig_verify_top.v:59-62）⇒ 本引擎用
//    **每个 64 B 字一条 AWLEN=0 突发**：单拍不可能跨 4 KB。槽按 2 KiB 对齐
//    （slot*2048），1500 B 帧最多 24 字，始终落在同一 4 KB 页内。
//  · 只有该帧**全部写响应 BRESP==OKAY** 之后才发布描述符（任务书 §2）；
//    任一 BRESP 非 OKAY ⇒ 不发布、计错、槽归还（不覆盖、不泄漏）。
//  · 校准完成前由上层用 calib 门控写出（本模块不自行判断校准）。
// =============================================================================
`timescale 1ns / 1ps

module relay17_ddr_wr #(
    parameter [31:0]  SLOT_BASE = 32'h0000_0000   // DDR 帧槽区基址（字节）
) (
    input  wire         clk,
    input  wire         rstn,

    // ---- 来自 user_clk_a 的帧流（64-bit beat，TLAST 界定一帧）----
    input  wire [63:0]  s_tdata,
    input  wire [7:0]   s_tkeep,
    input  wire         s_tlast,
    input  wire         s_tvalid,
    output wire         s_tready,

    // ---- 帧标签（ARM 时锁存）----
    input  wire [15:0]  tag_run,
    input  wire [15:0]  tag_txn,

    // ---- 槽池 ----
    output wire         alloc_req,
    input  wire         alloc_ok,
    input  wire [7:0]   alloc_slot,
    output reg          reclaim_valid,
    output wire [7:0]   reclaim_slot,

    // ---- 描述符发布（本域内消费）----
    output reg          desc_valid,
    input  wire         desc_ready,
    output wire [95:0]  desc_data,

    // ---- AXI4 写主口（512-bit，AWLEN=0）----
    output reg  [3:0]   m_axi_awid,
    output reg  [31:0]  m_axi_awaddr,
    output reg  [7:0]   m_axi_awlen,
    output wire [2:0]   m_axi_awsize,
    output wire [1:0]   m_axi_awburst,
    output wire [0:0]   m_axi_awlock,
    output wire [3:0]   m_axi_awcache,
    output wire [2:0]   m_axi_awprot,
    output wire [3:0]   m_axi_awqos,
    output reg          m_axi_awvalid,
    input  wire         m_axi_awready,
    output reg  [511:0] m_axi_wdata,
    output wire [63:0]  m_axi_wstrb,
    output reg          m_axi_wlast,
    output reg          m_axi_wvalid,
    input  wire         m_axi_wready,
    input  wire [3:0]   m_axi_bid,
    input  wire [1:0]   m_axi_bresp,
    input  wire         m_axi_bvalid,
    output reg          m_axi_bready,

    // ---- 状态与计数 ----
    output reg  [31:0]  cnt_frames,
    output reg  [31:0]  cnt_drops,
    output reg  [31:0]  cnt_bresp_err,
    output reg  [31:0]  cnt_bytes,
    output reg  [31:0]  cnt_keep_err,
    output wire         busy
);

    localparam [2:0] S_ACC = 3'd0;   // 攒帧（等首拍 / 收帧内 beat）
    localparam [2:0] S_WA  = 3'd1;   // 一个字：发 AW + W
    localparam [2:0] S_WD  = 3'd2;   // 等 AW/W 握手
    localparam [2:0] S_WB  = 3'd3;   // 等 B 响应
    localparam [2:0] S_PUB = 3'd4;   // 发布描述符

    reg [2:0]   state;

    reg [511:0] acc;              // 当前 512-bit 字
    reg [63:0]  acc_keep;         // 对应 WSTRB（lane 一一对应）
    reg [2:0]   acc_cnt;          // 字内已收 beat 数

    reg         frame_busy;
    reg         drop_mode;
    reg         have_slot;
    reg [7:0]   slot_cur;
    reg [5:0]   words_done;       // 本帧 B 成功的字数
    reg [15:0]  tail_keep;
    reg [15:0]  tail_cnt;
    reg         frame_last;       // 当前字是该帧末字
    reg         b_err;
    reg [15:0]  frame_bytes;
    reg [15:0]  frame_seq;
    reg         aw_done;
    reg         w_done;

    assign m_axi_awsize  = 3'b110;   // 2^6 = 64 B
    assign m_axi_awburst = 2'b01;    // INCR
    assign m_axi_awlock  = 1'b0;
    assign m_axi_awcache = 4'b0011;
    assign m_axi_awprot  = 3'b000;
    assign m_axi_awqos   = 4'b0000;

    assign m_axi_wstrb   = acc_keep;
    assign reclaim_slot  = slot_cur;
    assign busy          = (state != S_ACC) || frame_busy;

    wire frame_first = !frame_busy;
    assign alloc_req = (state == S_ACC) && frame_first && s_tvalid && !drop_mode;
    assign s_tready  = (state == S_ACC);

    // ???? have_slot ????????????? have_slot ???????
    // ??? T6 ?????????????????? X?????"??????"
    // ????????????
    wire acc_take   = s_tvalid && s_tready;
    wire acc_we     = acc_take && !drop_mode && (have_slot || (frame_first && alloc_ok));

    // 描述符 96 bit：{flags[7:0], txn[15:0], seq[15:0], last_keep[7:0],
    //                 bytes[15:0], slot[7:0], run[15:0], rsv[7:0]}
    assign desc_data = {8'h01, tag_txn, frame_seq, tail_keep[7:0],
                        frame_bytes, slot_cur, tag_run, 8'h00};

    // 8 位 keep 的置位数
    function [4:0] pop8;
        input [7:0] v;
        begin
            pop8 = v[0] + v[1] + v[2] + v[3] + v[4] + v[5] + v[6] + v[7];
        end
    endfunction

    // 尾字字节数 = tail_cnt*8 + pop8(tail_keep)
    wire [15:0] tail_bytes = {11'd0, tail_cnt[4:0], 3'b000} + {11'd0, pop8(tail_keep[7:0])};
    wire [31:0] word_addr  = SLOT_BASE + (slot_cur * 32'd2048) + (words_done * 32'd64);

    integer i;
    always @(posedge clk) begin
        if (!rstn) begin
            state         <= S_ACC;
            acc           <= 512'd0;
            acc_keep      <= 64'd0;
            acc_cnt       <= 3'd0;
            frame_busy    <= 1'b0;
            drop_mode     <= 1'b0;
            have_slot     <= 1'b0;
            slot_cur      <= 8'd0;
            words_done    <= 6'd0;
            tail_keep     <= 16'd0;
            tail_cnt      <= 16'd0;
            frame_last    <= 1'b0;
            b_err         <= 1'b0;
            frame_bytes   <= 16'd0;
            frame_seq     <= 16'd0;
            aw_done       <= 1'b0;
            w_done        <= 1'b0;
            m_axi_awid    <= 4'd0;
            m_axi_awaddr  <= 32'd0;
            m_axi_awlen   <= 8'd0;
            m_axi_awvalid <= 1'b0;
            m_axi_wdata   <= 512'd0;
            m_axi_wlast   <= 1'b0;
            m_axi_wvalid  <= 1'b0;
            m_axi_bready  <= 1'b0;
            desc_valid    <= 1'b0;
            reclaim_valid <= 1'b0;
            cnt_frames    <= 32'd0;
            cnt_drops     <= 32'd0;
            cnt_bresp_err <= 32'd0;
            cnt_bytes     <= 32'd0;
            cnt_keep_err  <= 32'd0;
        end else begin
            reclaim_valid <= 1'b0;

            case (state)
            // ============================================================
            S_ACC: begin
                m_axi_bready <= 1'b0;
                if (s_tvalid && s_tready) begin
                    // ---- 帧首拍：取槽 ----
                    if (frame_first) begin
                        frame_busy <= 1'b1;
                        frame_last <= 1'b0;
                        b_err      <= 1'b0;
                        words_done <= 6'd0;
                        frame_seq  <= frame_seq + 16'd1;
                        if (alloc_ok) begin
                            have_slot <= 1'b1;
                            drop_mode <= 1'b0;
                            slot_cur  <= alloc_slot;
                        end else begin
                            have_slot <= 1'b0;
                            drop_mode <= 1'b1;
                            cnt_drops <= cnt_drops + 32'd1;
                        end
                    end
                    // ---- 数据进 512-bit 累加器（丢弃态不写）----
                    if (acc_we) begin
                        case (acc_cnt)
                        3'd0: acc[ 63:  0] <= s_tdata;
                        3'd1: acc[127: 64] <= s_tdata;
                        3'd2: acc[191:128] <= s_tdata;
                        3'd3: acc[255:192] <= s_tdata;
                        3'd4: acc[319:256] <= s_tdata;
                        3'd5: acc[383:320] <= s_tdata;
                        3'd6: acc[447:384] <= s_tdata;
                        default: acc[511:448] <= s_tdata;
                        endcase
                        acc_keep[acc_cnt*8 +: 8] <= s_tkeep;
                    end
                    // 非尾拍却带不满 keep（按 A-S0 约定只有尾拍可短）——记录不中断
                    if (!s_tlast && (s_tkeep != 8'hFF)) begin
                        cnt_keep_err <= cnt_keep_err + 32'd1;
                    end

                    if (drop_mode) begin
                        if (s_tlast) begin
                            frame_busy <= 1'b0;
                            drop_mode  <= 1'b0;
                            acc_cnt    <= 3'd0;
                            words_done <= 6'd0;
                        end
                    end else if (s_tlast) begin
                        tail_keep  <= {8'h00, s_tkeep};
                        tail_cnt   <= {13'd0, acc_cnt};
                        frame_last <= 1'b1;
                        acc_cnt    <= 3'd0;
                        state      <= S_WA;
                    end else if (acc_cnt == 3'd7) begin
                        acc_cnt <= 3'd0;
                        state   <= S_WA;
                    end else begin
                        acc_cnt <= acc_cnt + 3'd1;
                    end
                end
            end
            // ============================================================
            S_WA: begin
                m_axi_awaddr  <= word_addr;
                m_axi_awlen   <= 8'd0;
                m_axi_awvalid <= 1'b1;
                m_axi_awid    <= 4'd0;
                m_axi_wdata   <= acc;
                m_axi_wlast   <= 1'b1;     // AWLEN=0 ⇒ 每拍都是末拍
                m_axi_wvalid  <= 1'b1;
                aw_done       <= 1'b0;
                w_done        <= 1'b0;
                state         <= S_WD;
            end
            // ============================================================
            S_WD: begin
                if (m_axi_awvalid && m_axi_awready) begin
                    m_axi_awvalid <= 1'b0;
                    aw_done       <= 1'b1;
                end
                if (m_axi_wvalid && m_axi_wready) begin
                    m_axi_wvalid <= 1'b0;
                    w_done       <= 1'b1;
                end
                if ((aw_done || (m_axi_awvalid && m_axi_awready)) &&
                    (w_done  || (m_axi_wvalid  && m_axi_wready))) begin
                    m_axi_awvalid <= 1'b0;
                    m_axi_wvalid  <= 1'b0;
                    m_axi_bready  <= 1'b1;
                    state         <= S_WB;
                end
            end
            // ============================================================
            S_WB: begin
                if (m_axi_bvalid && m_axi_bready) begin
                    m_axi_bready <= 1'b0;
                    if (m_axi_bresp != 2'b00) begin
                        b_err         <= 1'b1;
                        cnt_bresp_err <= cnt_bresp_err + 32'd1;
                    end
                    if (frame_last) begin
                        frame_bytes <= {11'd0, words_done[4:0], 6'b000000} + tail_bytes;
                        if ((b_err || (m_axi_bresp != 2'b00)) || !have_slot) begin
                            // 坏响应 / 无槽：不发布，槽归还，计丢帧
                            reclaim_valid <= 1'b1;
                            cnt_drops     <= cnt_drops + 32'd1;
                            frame_busy    <= 1'b0;
                            have_slot     <= 1'b0;
                            words_done    <= 6'd0;
                            state         <= S_ACC;
                        end else begin
                            desc_valid <= 1'b1;
                            state      <= S_PUB;
                        end
                    end else begin
                        words_done <= words_done + 6'd1;
                        state      <= S_ACC;
                        // 槽容量保护：2 KiB = 32 字，超长即丢弃余下并回收
                        if (words_done == 6'd31) begin
                            drop_mode     <= 1'b1;
                            reclaim_valid <= 1'b1;
                            cnt_drops     <= cnt_drops + 32'd1;
                        end
                    end
                end
            end
            // ============================================================
            S_PUB: begin
                if (desc_ready) begin
                    desc_valid <= 1'b0;
                    cnt_frames <= cnt_frames + 32'd1;
                    cnt_bytes  <= cnt_bytes + {16'd0, frame_bytes};
                    frame_busy <= 1'b0;
                    have_slot  <= 1'b0;
                    words_done <= 6'd0;
                    state      <= S_ACC;
                end
            end
            default: state <= S_ACC;
            endcase
        end
    end

endmodule
