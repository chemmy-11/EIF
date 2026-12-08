//=============================================================================
// relay3_beat_fifo.v — 帧保留式 64-bit beat 跨域 FIFO（prj15 v2.0 中继）
//-----------------------------------------------------------------------------
// 以 UltraScale XPM FIFO 的 FWFT 读接口为基础，提供帧边界和容量保护：
//   1) 73 bit 负载 = {tlast, tkeep[7:0], tdata[63:0]}，帧边界随数据走；
//   2) **整帧预留**：帧首检查剩余空间 >= MAX_BEATS，不够就整帧丢弃（drain 到
//      tlast）并计数。这样 FIFO 永远不会在帧中间溢出，下游不会收到半帧。
//      代价 = 突发时按整帧丢，收益 = 帧完整性硬保证（与 issue #24 §2 的
//      "出现不足时留拒绝或溢出计数" 一致）。
//   3) 读侧 flush：源链路 down 时把残留半帧 drain 到 tlast 再恢复，
//      防止复位后把半帧当完整帧发出去。
//
// 两个时钟域：wr_clk（源 Aurora user_clk）/ rd_clk（目的 Aurora user_clk）。
// 复位用各域的系统复位（不含 channel_up），FIFO 指针不会被链路抖动打乱。
//=============================================================================
`timescale 1ns / 1ps

module relay3_beat_fifo #(
    parameter integer AW        = 10,      // 深度 = 2**AW beats
    parameter integer MAX_BEATS = 320      // 单帧最大 beat 数预留（1600B / 8 = 200，留余量）
) (
    // ---- 写侧（源域）----
    input  wire        wr_clk,
    input  wire        wr_rst_n,
    input  wire [63:0] s_tdata,
    input  wire [7:0]  s_tkeep,
    input  wire        s_tlast,
    input  wire        s_tvalid,
    output reg  [31:0] o_drop_frames,      // 因预留不足被整帧丢弃的帧数
    output reg  [31:0] o_drop_beats,       // 被丢弃的 beat 数（幅度参考）
    output reg  [31:0] o_wr_frames,        // 实际写入 FIFO 的帧数
    output reg  [11:0] o_peak_level,       // 写侧占用峰值（beat）
    output wire [AW:0] wr_level_o,
    // ---- 读侧（目的域）----
    input  wire        rd_clk,
    input  wire        rd_rst_n,
    input  wire        flush,              // 1 = 源链路丢失：drain 到 tlast
    output wire [63:0] m_tdata,
    output wire [7:0]  m_tkeep,
    output wire        m_tlast,
    output wire        m_tvalid,
    input  wire        m_tready,
    output reg  [31:0] o_flush_frames,     // 被 flush drain 掉的残留帧数
    output wire [AW:0] rd_level_o
);

    localparam integer DEPTH = (1 << AW);

    wire [72:0] wr_data = {s_tlast, s_tkeep, s_tdata};
    wire [72:0] rd_data;
    wire        prog_full;
    wire        wr_busy;
    wire        rd_busy;
    wire        fifo_empty;
    wire        rd_empty = fifo_empty | rd_busy | ~rd_rst_n;
    wire [AW:0] wr_level;
    wire [AW:0] rd_level;
    reg         wr_en;
    (* ASYNC_REG = "TRUE" *) reg [1:0] fifo_reset_sync = 2'b11;
    wire fifo_reset = fifo_reset_sync[1];
    wire write_ready = wr_rst_n && !fifo_reset && !wr_busy;
    always @(posedge wr_clk)
        fifo_reset_sync <= {fifo_reset_sync[0], ~wr_rst_n};

    assign wr_level_o = wr_level;
    assign rd_level_o = rd_level;
    assign m_tvalid   = ~rd_empty;
    assign m_tdata    = rd_data[63:0];
    assign m_tkeep    = rd_data[71:64];
    assign m_tlast    = rd_data[72];

    // ---------------------------------------------------------------------
    // 写侧：帧首预留判定
    // ---------------------------------------------------------------------
    reg        in_frame;
    reg        drop_f;
    wire       frame_start = s_tvalid & ~in_frame;
    wire       free_ok     = !prog_full && write_ready;

    always @* begin
        if (frame_start) wr_en = s_tvalid & free_ok;
        else             wr_en = s_tvalid & ~drop_f;
    end

    always @(posedge wr_clk or negedge wr_rst_n) begin
        if (!wr_rst_n) begin
            in_frame      <= 1'b0;
            drop_f        <= 1'b0;
            o_drop_frames <= 32'd0;
            o_drop_beats  <= 32'd0;
            o_wr_frames   <= 32'd0;
            o_peak_level  <= 12'd0;
        end
        else begin
            if (wr_level > o_peak_level) o_peak_level <= {1'b0, wr_level};

            if (s_tvalid) begin
                in_frame <= ~s_tlast;
                if (frame_start) begin
                    drop_f <= ~free_ok;
                    if (!free_ok) o_drop_frames <= o_drop_frames + 32'd1;
                end
                else begin
                    if (drop_f) o_drop_beats <= o_drop_beats + 32'd1;
                    if (s_tlast) drop_f <= 1'b0;
                end
                if (wr_en && write_ready && s_tlast) o_wr_frames <= o_wr_frames + 32'd1;
            end
        end
    end

    // ---------------------------------------------------------------------
    // 读侧：flush 时 drain 到 tlast
    // ---------------------------------------------------------------------
    reg draining;
    reg rd_en_r;

    always @* begin
        if (draining) rd_en_r = ~rd_empty;
        else          rd_en_r = (~rd_empty) & m_tready;
    end

    always @(posedge rd_clk or negedge rd_rst_n) begin
        if (!rd_rst_n) begin
            draining      <= 1'b0;
            o_flush_frames<= 32'd0;
        end
        else begin
            if (flush)
                draining <= 1'b1;
            else if (draining && (rd_empty || m_tlast))
                draining <= 1'b0;

            if (draining && ~rd_empty && m_tlast)
                o_flush_frames <= o_flush_frames + 32'd1;
        end
    end

    // ---------------------------------------------------------------------
    // BRAM read port and pointer synchronization are implemented by XPM.
    // A few spare beats cover the registered programmable-full indication.
    // Both domains reset from the same board reset. XPM holds the read port
    // unavailable until its clock-domain reset handshake completes.
    // ---------------------------------------------------------------------
    xpm_fifo_async #(
        .FIFO_MEMORY_TYPE("block"),
        .ECC_MODE("no_ecc"),
        .FIFO_WRITE_DEPTH(DEPTH),
        .WRITE_DATA_WIDTH(73),
        .READ_DATA_WIDTH(73),
        .READ_MODE("fwft"),
        .FIFO_READ_LATENCY(0),
        .RELATED_CLOCKS(0),
        .CDC_SYNC_STAGES(2),
        .WR_DATA_COUNT_WIDTH(AW + 1),
        .RD_DATA_COUNT_WIDTH(AW + 1),
        .PROG_FULL_THRESH(DEPTH - MAX_BEATS - 8),
        .USE_ADV_FEATURES("0406")
    ) u_fifo (
        .rst(fifo_reset),
        .wr_clk(wr_clk),
        .wr_en(wr_en && write_ready),
        .din(wr_data),
        .full(),
        .prog_full(prog_full),
        .wr_data_count(wr_level),
        .wr_rst_busy(wr_busy),
        .overflow(), .almost_full(), .wr_ack(),
        .rd_clk(rd_clk),
        .rd_en(rd_en_r),
        .dout(rd_data),
        .empty(fifo_empty),
        .rd_data_count(rd_level),
        .rd_rst_busy(rd_busy),
        .prog_empty(), .underflow(), .almost_empty(), .data_valid(),
        .sleep(1'b0),
        .injectsbiterr(1'b0),
        .injectdbiterr(1'b0),
        .sbiterr(), .dbiterr()
    );

endmodule
