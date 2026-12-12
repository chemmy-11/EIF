// =============================================================================
// relay17_ddr_rd.v -- DDR 槽帧读出 → SFPB TX（受 G2 门控许可）
// -----------------------------------------------------------------------------
// 域：ui_clk。许可（start_req）来自 user_clk_b 的 TxGate，经 xpm_cdc_handshake
// 跨域；本模块消费一次即回 start_ack（4 相握手 dest 侧）。
//
// 帧级单突发：ARLEN = ceil(bytes/64)-1（≤31；槽 2 KiB 对齐 ⇒ 永不跨 4 KB），
// 每个 512-bit R 拍拆成最多 8 个 64-bit beat 推入输出异步 FIFO；末 beat 用描述
// 符里的 last_keep 收窄并置 TLAST（A-S0 尾拍约定）。末 beat 交付后才回收槽。
//
// 输出为组合（o_* 直接由当前状态驱动），避免"索引先走、数据晚一拍"的错位。
// =============================================================================
`timescale 1ns / 1ps

module relay17_ddr_rd #(
    parameter [31:0]  SLOT_BASE = 32'h0000_0000
) (
    input  wire         clk,
    input  wire         rstn,

    // ---- 描述符（来自 relay17_ddr_wr 的发布）----
    input  wire         desc_valid,
    output reg          desc_ready,
    input  wire [95:0]  desc_data,

    // ---- G2 许可（跨域 4 相握手 dest 侧）----
    input  wire         start_req,     // 电平，保持到 start_ack
    output reg          start_ack,     // 单周期

    // ---- 槽回收 ----
    output reg          reclaim_valid,
    output wire [7:0]   reclaim_slot,

    // ---- AXI4 读主口 ----
    output reg  [3:0]   m_axi_arid,
    output reg  [31:0]  m_axi_araddr,
    output reg  [7:0]   m_axi_arlen,
    output wire [2:0]   m_axi_arsize,
    output wire [1:0]   m_axi_arburst,
    output wire [0:0]   m_axi_arlock,
    output wire [3:0]   m_axi_arcache,
    output wire [2:0]   m_axi_arprot,
    output wire [3:0]   m_axi_arqos,
    output reg          m_axi_arvalid,
    input  wire         m_axi_arready,
    input  wire [511:0] m_axi_rdata,
    input  wire [1:0]   m_axi_rresp,
    input  wire         m_axi_rlast,
    input  wire         m_axi_rvalid,
    output reg          m_axi_rready,

    // ---- 输出流（到 user_clk_b 异步 FIFO；组合输出）----
    output wire [63:0]  o_tdata,
    output wire [7:0]   o_tkeep,
    output wire         o_tlast,
    output wire         o_tvalid,
    input  wire         o_tready,

    // ---- 计数 ----
    output reg  [31:0]  cnt_frames,
    output reg  [31:0]  cnt_bytes,
    output reg  [31:0]  cnt_err,
    output wire         busy
);

    localparam [2:0] S_IDLE = 3'd0;
    localparam [2:0] S_AR   = 3'd1;
    localparam [2:0] S_RCV  = 3'd2;
    localparam [2:0] S_EMIT = 3'd3;

    reg [2:0]   state;

    reg [7:0]   slot_cur;
    reg [15:0]  bytes_cur;
    reg [7:0]   keep_cur;
    reg [5:0]   words_cur;

    reg [511:0] word;
    reg [2:0]   sub_idx;
    reg [15:0]  subs_left;      // 含当前子拍的剩余子拍数

    assign m_axi_arsize  = 3'b110;
    assign m_axi_arburst = 2'b01;
    assign m_axi_arlock  = 1'b0;
    assign m_axi_arcache = 4'b0011;
    assign m_axi_arprot  = 3'b000;
    assign m_axi_arqos   = 4'b0000;
    assign reclaim_slot  = slot_cur;
    assign busy          = (state != S_IDLE);

    // desc 布局：[31:24] slot, [47:32] bytes, [55:48] last_keep
    wire [7:0]  d_slot  = desc_data[31:24];
    wire [15:0] d_bytes = desc_data[47:32];
    wire [7:0]  d_keep  = desc_data[55:48];
    wire [5:0]  d_words = (d_bytes + 16'd63) >> 6;
    wire [15:0] d_subs  = (d_bytes + 16'd7)  >> 3;

    // 子拍数据（组合）
    reg [63:0] sub_data;
    always @* begin
        case (sub_idx)
        3'd0: sub_data = word[ 63:  0];
        3'd1: sub_data = word[127: 64];
        3'd2: sub_data = word[191:128];
        3'd3: sub_data = word[255:192];
        3'd4: sub_data = word[319:256];
        3'd5: sub_data = word[383:320];
        3'd6: sub_data = word[447:384];
        default: sub_data = word[511:448];
        endcase
    end

    wire last_sub = (subs_left == 16'd1);
    assign o_tvalid = (state == S_EMIT);
    assign o_tdata  = sub_data;
    assign o_tkeep  = last_sub ? keep_cur : 8'hFF;
    assign o_tlast  = last_sub;

    always @(posedge clk) begin
        if (!rstn) begin
            state         <= S_IDLE;
            desc_ready    <= 1'b0;
            start_ack     <= 1'b0;
            reclaim_valid <= 1'b0;
            m_axi_arid    <= 4'd1;
            m_axi_araddr  <= 32'd0;
            m_axi_arlen   <= 8'd0;
            m_axi_arvalid <= 1'b0;
            m_axi_rready  <= 1'b0;
            slot_cur      <= 8'd0;
            bytes_cur     <= 16'd0;
            keep_cur      <= 8'd0;
            words_cur     <= 6'd0;
            word          <= 512'd0;
            sub_idx       <= 3'd0;
            subs_left     <= 16'd0;
            cnt_frames    <= 32'd0;
            cnt_bytes     <= 32'd0;
            cnt_err       <= 32'd0;
        end else begin
            reclaim_valid <= 1'b0;
            // start_ack 是四相握手的 dest 侧确认：DEST_EXT_HSK=1 要求它保持到
            // start_req（dest_req）撤除。原先当单拍脉冲用，XPM 可能采不到，
            // 表现就是第二次许可拿不到确认（PC1 2026-12-12 的 dest_req=2/dest_ack=1）。
            if (!start_req) start_ack <= 1'b0;

            case (state)
            // ============================================================
            S_IDLE: begin
                if (start_req && desc_valid) begin
                    desc_ready <= 1'b1;      // 弹出描述符（下一拍复位）
                    start_ack  <= 1'b1;      // 许可已消费（保持到 req 撤除）
                    slot_cur   <= d_slot;
                    bytes_cur  <= d_bytes;
                    keep_cur   <= d_keep;
                    words_cur  <= d_words;
                    subs_left  <= d_subs;
                    if (d_bytes == 16'd0) begin
                        reclaim_valid <= 1'b1;   // 空帧直接回收
                        cnt_err       <= cnt_err + 32'd1;
                        state         <= S_IDLE;
                    end else begin
                        state <= S_AR;
                    end
                end
            end
            // ============================================================
            S_AR: begin
                desc_ready    <= 1'b0;
                m_axi_araddr  <= SLOT_BASE + (slot_cur * 32'd2048);
                m_axi_arlen   <= {2'b00, words_cur} - 8'd1;
                m_axi_arvalid <= 1'b1;
                state         <= S_RCV;
            end
            // ============================================================
            S_RCV: begin
                m_axi_rready <= 1'b1;
                if (m_axi_arvalid && m_axi_arready) begin
                    m_axi_arvalid <= 1'b0;
                end
                if (m_axi_rvalid && m_axi_rready) begin
                    m_axi_rready <= 1'b0;
                    word         <= m_axi_rdata;
                    sub_idx      <= 3'd0;
                    if (m_axi_rresp != 2'b00) begin
                        cnt_err <= cnt_err + 32'd1;
                    end
                    state <= S_EMIT;
                end
            end
            // ============================================================
            S_EMIT: begin
                if (o_tready) begin
                    if (last_sub) begin
                        // 整帧末拍已交付 → 回收槽 + 计数
                        reclaim_valid <= 1'b1;
                        cnt_frames    <= cnt_frames + 32'd1;
                        cnt_bytes     <= cnt_bytes + {16'd0, bytes_cur};
                        subs_left     <= 16'd0;
                        sub_idx       <= 3'd0;
                        state         <= S_IDLE;
                    end else begin
                        subs_left <= subs_left - 16'd1;
                        if (sub_idx == 3'd7) begin
                            sub_idx <= 3'd0;
                            state   <= S_RCV;    // 取下一个 512-bit 字
                        end else begin
                            sub_idx <= sub_idx + 3'd1;
                        end
                    end
                end
            end
            default: state <= S_IDLE;
            endcase
        end
    end

endmodule
