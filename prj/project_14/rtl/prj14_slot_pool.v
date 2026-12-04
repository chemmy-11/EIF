// =============================================================================
// prj14_slot_pool.v — 帧槽池（32 × 2 KiB，跨时钟域发布与回收）
// -----------------------------------------------------------------------------
// 依据：M1 构建计划 §3.2「入口/出口各 32×2KiB 帧槽（预留→写完校验→跨域发布
//       {slot,len,seq,epoch}→发完回收）」
//
// 结构
//   frame_slot_ram     数据存储（已验证：docs/VERIFY_prj14_frame_slot_ram_2026-12-03.md）
//   prj14_cdc_fifo ×2  描述符 ingress→egress、槽号回收 egress→ingress
//                       （已验证：docs/VERIFY_prj14_cdc_fifo_2026-12-03.md）
//   32 位空闲位图 + 最低位优先编码   不用栈，避免上电初始化序列
//
// 为什么用位图而不是栈
//   栈要「把 0..31 填进去」的初始化过程（综合后要么上电初值要么复位序列）；
//   位图只要一次复位置全 1，且分配/就地回收/跨域回收可以同拍并行更新。
//   代价是分配多一个 32→5 优先编码器（组合，约 5 级 LUT）。
//
// 安全不变式（决定了描述符 FIFO 不可能溢出）
//   槽被占用 ⇒ 要么某帧正在写它，要么它的描述符在 FIFO 里/发送中。槽只有两种释放：
//   帧被判作废（就地回收）、帧被读完（经回收 FIFO）。⇒ 待读描述符数 ≤ 占用槽数 ≤ 32，
//   而 desc FIFO 深 32，故发布路径永不因满而丢描述符，不需要额外反压逻辑。
//
// 写侧（clk_wr，125 MHz）
//   字节边收边打包：每 8 字节凑一个 64 位字，字节 k 落在 data[8k+7:8k]
//   （与契约 §3 的 64 位拍小端映射一致，可直接喂 record_tx）。
//   帧尾（s_tlast 同拍给 s_ok / s_len）发布条件：
//     s_ok && 有空槽 && 未溢出 && s_len == 实际写入字节数 && 20 ≤ len ≤ 2048
//   不发布则就地回收槽，并按「无槽 / 坏帧 / 长度不符」三类分别计数。
//
// 读侧（clk_rd，156.25 MHz）
//   弹描述符 → 逐字节流出。每 8 字节一次 1 拍 RAM 读等待（利用率 8/9）。
//   最坏供给 ≈ 156.25 × 8/9 ≈ 139 MB/s > GE1 线速 121 MB/s，故不影响 1 GbE 线速。
//   **这是有意的取舍**：不为此加二级预取寄存器，换取状态机简单可验证。
// =============================================================================
`default_nettype none

`include "prj14_pkg.vh"

module prj14_slot_pool #(
    parameter integer SLOT_NUM    = `P14_SLOT_NUM,      // 32
    parameter integer SLOT_IDX_W  = `P14_SLOT_IDX_W,    // 5
    parameter integer WORD_ADDR_W = 8,                  // 256 字/槽
    parameter integer MAXLEN      = 2048
) (
    // ---------------- 写侧（ingress 域）----------------
    input  wire                       clk_wr,
    input  wire                       rst_wr,
    input  wire [7:0]                 s_tdata,
    input  wire                       s_tvalid,
    input  wire                       s_tlast,
    input  wire                       s_ok,          // 与 s_tlast 同拍
    input  wire [11:0]                s_len,         // 与 s_tlast 同拍
    input  wire [15:0]                epoch,
    output reg  [15:0]                cnt_pub,
    output reg  [15:0]                cnt_drop_noslot,
    output reg  [15:0]                cnt_drop_bad,
    output reg  [15:0]                cnt_drop_len,
    output reg  [5:0]                 free_cnt,

    // ---------------- 读侧（egress 域）----------------
    input  wire                       clk_rd,
    input  wire                       rst_rd,
    output wire                       e_tvalid,
    output wire [7:0]                 e_tdata,
    output wire                       e_tlast,
    input  wire                       e_ready,
    output wire [11:0]                e_len,
    output wire [31:0]                e_seq,
    output wire [15:0]                e_epoch,
    output reg  [15:0]                cnt_sent
);

    localparam integer DESC_W = 16 + 32 + 12 + SLOT_IDX_W;   // {epoch,seq,len,slot}

    // =========================================================================
    // 存储
    // =========================================================================
    wire                    ram_wr_en;
    wire [SLOT_IDX_W-1:0]   ram_wr_slot;
    wire [WORD_ADDR_W-1:0]  ram_wr_addr;
    wire [63:0]             ram_wr_data;
    wire                    ram_rd_en;
    wire [SLOT_IDX_W-1:0]   ram_rd_slot;
    wire [WORD_ADDR_W-1:0]  ram_rd_addr;
    wire [63:0]             ram_rd_data;
    wire                    ram_rd_valid;

    frame_slot_ram #(
        .SLOT_NUM    (SLOT_NUM),
        .WORD_ADDR_W (WORD_ADDR_W),
        .SLOT_IDX_W  (SLOT_IDX_W)
    ) u_ram (
        .clk_wr   (clk_wr),
        .clk_rd   (clk_rd),
        .wr_en    (ram_wr_en),
        .wr_slot  (ram_wr_slot),
        .wr_addr  (ram_wr_addr),
        .wr_data  (ram_wr_data),
        .rd_en    (ram_rd_en),
        .rd_slot  (ram_rd_slot),
        .rd_addr  (ram_rd_addr),
        .rd_data  (ram_rd_data),
        .rd_valid (ram_rd_valid)
    );

    // =========================================================================
    // 跨域：描述符 ingress -> egress
    // =========================================================================
    wire                  desc_wr_en;
    wire [DESC_W-1:0]     desc_wr_data;
    wire                  desc_wr_full_unused;
    wire                  desc_rd_en;
    wire [DESC_W-1:0]     desc_rd_data;
    wire                  desc_rd_valid;
    wire                  desc_rd_empty;

    prj14_cdc_fifo #(.WIDTH(DESC_W), .ADDR_W(5)) u_desc_fifo (
        .wr_clk  (clk_wr),
        .wr_rst  (rst_wr),
        .wr_en   (desc_wr_en),
        .wr_data (desc_wr_data),
        .wr_full (desc_wr_full_unused),
        .rd_clk  (clk_rd),
        .rd_rst  (rst_rd),
        .rd_en   (desc_rd_en),
        .rd_data (desc_rd_data),
        .rd_valid(desc_rd_valid),
        .rd_empty(desc_rd_empty)
    );

    // =========================================================================
    // 跨域：槽号回收 egress -> ingress
    // =========================================================================
    wire                  rel_wr_en;
    wire [SLOT_IDX_W-1:0] rel_wr_data;
    wire                  rel_wr_full_unused;
    wire                  rel_rd_en;
    wire [SLOT_IDX_W-1:0] rel_rd_data;
    wire                  rel_rd_valid;
    wire                  rel_rd_empty;

    prj14_cdc_fifo #(.WIDTH(SLOT_IDX_W), .ADDR_W(5)) u_rel_fifo (
        .wr_clk  (clk_rd),
        .wr_rst  (rst_rd),
        .wr_en   (rel_wr_en),
        .wr_data (rel_wr_data),
        .wr_full (rel_wr_full_unused),
        .rd_clk  (clk_wr),
        .rd_rst  (rst_wr),
        .rd_en   (rel_rd_en),
        .rd_data (rel_rd_data),
        .rd_valid(rel_rd_valid),
        .rd_empty(rel_rd_empty)
    );

    // =========================================================================
    // 写侧
    // =========================================================================
    reg  [SLOT_NUM-1:0]   free_mask;
    reg  [SLOT_IDX_W-1:0] cur_slot;
    reg                   have_slot;
    reg                   in_frame;
    reg  [11:0]           wr_byte;
    reg  [63:0]           wacc;
    reg                   overflow;
    reg  [31:0]           seq_cnt;

    // 最低位优先编码：m 的最低位 1 的位号
    function [SLOT_IDX_W-1:0] ffs(input [SLOT_NUM-1:0] m);
        integer i;
        begin
            ffs = {SLOT_IDX_W{1'b0}};
            for (i = SLOT_NUM-1; i >= 0; i = i - 1)
                if (m[i]) ffs = i[SLOT_IDX_W-1:0];
        end
    endfunction

    wire [SLOT_IDX_W-1:0] alloc_slot = ffs(free_mask);
    wire                  can_alloc  = |free_mask;

    wire start_fire = s_tvalid && !in_frame;
    wire byte_fire  = s_tvalid && (start_fire || in_frame);
    wire alloc_now  = start_fire && can_alloc;

    wire [SLOT_IDX_W-1:0] slot_use = start_fire ? alloc_slot : cur_slot;
    wire                  have_slot_ok = start_fire ? can_alloc : have_slot;

    wire [2:0]  bpos       = wr_byte[2:0];
    wire [63:0] wdata_next = wacc | ({56'd0, s_tdata} << {bpos, 3'b000});
    wire        wr_active  = byte_fire && have_slot_ok && !overflow;
    wire        wr_word    = wr_active && ((bpos == 3'd7) || s_tlast);

    assign ram_wr_en   = wr_word;
    assign ram_wr_slot = slot_use;
    assign ram_wr_addr = wr_byte[10:3];
    assign ram_wr_data = wdata_next;

    wire [11:0] len_final = wr_byte + 12'd1;
    wire        len_ok    = (s_len == len_final) && (len_final >= 12'd20) &&
                            (len_final <= MAXLEN[11:0]);
    wire        pub_fire  = s_tlast && byte_fire && have_slot_ok && s_ok && !overflow && len_ok;

    assign desc_wr_en   = pub_fire;
    assign desc_wr_data = {epoch, seq_cnt, len_final, slot_use};

    wire reclaim_now  = s_tlast && byte_fire && have_slot_ok && !pub_fire;
    wire rel_pop_fire = rel_rd_valid;

    wire [SLOT_NUM-1:0] alloc_mask   = alloc_now    ? ({{(SLOT_NUM-1){1'b0}}, 1'b1} << alloc_slot)  : {SLOT_NUM{1'b0}};
    wire [SLOT_NUM-1:0] reclaim_mask = reclaim_now  ? ({{(SLOT_NUM-1){1'b0}}, 1'b1} << slot_use)    : {SLOT_NUM{1'b0}};
    wire [SLOT_NUM-1:0] rel_mask     = rel_pop_fire ? ({{(SLOT_NUM-1){1'b0}}, 1'b1} << rel_rd_data) : {SLOT_NUM{1'b0}};

    assign rel_rd_en = !rel_rd_empty && !alloc_now;

    always @(posedge clk_wr) begin
        if (rst_wr) begin
            free_mask       <= {SLOT_NUM{1'b1}};
            free_cnt        <= SLOT_NUM[5:0];
            cur_slot        <= {SLOT_IDX_W{1'b0}};
            have_slot       <= 1'b0;
            in_frame        <= 1'b0;
            wr_byte         <= 12'd0;
            wacc            <= 64'd0;
            overflow        <= 1'b0;
            seq_cnt         <= 32'd0;
            cnt_pub         <= 16'd0;
            cnt_drop_noslot <= 16'd0;
            cnt_drop_bad    <= 16'd0;
            cnt_drop_len    <= 16'd0;
        end else begin
            // ---- 空闲位图：分配 / 就地回收 / 跨域回收 同拍并行 ----
            free_mask <= (free_mask & ~alloc_mask) | reclaim_mask | rel_mask;

            // ---- 空闲计数（同拍一进一出则不变）----
            if (alloc_now && !(reclaim_now || rel_pop_fire)) begin
                if (free_cnt != 6'd0) free_cnt <= free_cnt - 6'd1;
            end else if (!alloc_now && (reclaim_now || rel_pop_fire)) begin
                if (free_cnt != SLOT_NUM[5:0]) free_cnt <= free_cnt + 6'd1;
            end

            // ---- 槽锁存 ----
            if (start_fire) begin
                have_slot <= can_alloc;
                if (can_alloc) cur_slot <= alloc_slot;
            end

            // ---- 数据打包 ----
            if (byte_fire) begin
                if (bpos == 3'd7) wacc <= 64'd0;
                else              wacc <= wdata_next;
                wr_byte <= wr_byte + 12'd1;
                if (wr_byte == MAXLEN[11:0]) overflow <= 1'b1;
            end

            // ---- 帧尾 ----
            if (s_tlast && byte_fire) begin
                in_frame <= 1'b0;
                wr_byte  <= 12'd0;
                wacc     <= 64'd0;
                overflow <= 1'b0;
                if (pub_fire) begin
                    seq_cnt <= seq_cnt + 32'd1;
                    if (cnt_pub != 16'hFFFF) cnt_pub <= cnt_pub + 16'd1;
                end else if (!have_slot_ok) begin
                    if (cnt_drop_noslot != 16'hFFFF) cnt_drop_noslot <= cnt_drop_noslot + 16'd1;
                end else if (!s_ok || overflow) begin
                    if (cnt_drop_bad != 16'hFFFF) cnt_drop_bad <= cnt_drop_bad + 16'd1;
                end else begin
                    if (cnt_drop_len != 16'hFFFF) cnt_drop_len <= cnt_drop_len + 16'd1;
                end
            end else if (start_fire) begin
                in_frame <= 1'b1;
            end
        end
    end

    // =========================================================================
    // 读侧
    // =========================================================================
    localparam [1:0] ST_IDLE   = 2'd0,
                     ST_WDESC  = 2'd1,
                     ST_STREAM = 2'd2;

    reg [1:0]            st;
    reg [SLOT_IDX_W-1:0] r_slot;
    reg [11:0]           r_len;
    reg [31:0]           r_seq;
    reg [15:0]           r_epoch;
    reg [11:0]           r_idx;
    reg [2:0]            r_bpos;
    reg [63:0]           r_wbuf;
    reg                  r_bufv;
    reg                  r_issued;

    assign desc_rd_en  = (st == ST_IDLE) && !desc_rd_empty;
    assign e_tvalid    = (st == ST_STREAM) && r_bufv;
    assign e_tdata     = r_wbuf[{r_bpos, 3'b000} +: 8];
    assign e_tlast     = e_tvalid && (r_idx == r_len - 12'd1);
    assign e_len       = r_len;
    assign e_seq       = r_seq;
    assign e_epoch     = r_epoch;

    wire frame_done = e_tvalid && e_ready && (r_idx == r_len - 12'd1);
    wire need_word  = (st == ST_STREAM) && !r_bufv && !r_issued;

    assign ram_rd_en   = need_word;
    assign ram_rd_slot = r_slot;
    assign ram_rd_addr = r_idx[10:3];

    assign rel_wr_en   = frame_done;
    assign rel_wr_data = r_slot;

    always @(posedge clk_rd) begin
        if (rst_rd) begin
            st       <= ST_IDLE;
            r_slot   <= {SLOT_IDX_W{1'b0}};
            r_len    <= 12'd0;
            r_seq    <= 32'd0;
            r_epoch  <= 16'd0;
            r_idx    <= 12'd0;
            r_bpos   <= 3'd0;
            r_wbuf   <= 64'd0;
            r_bufv   <= 1'b0;
            r_issued <= 1'b0;
            cnt_sent <= 16'd0;
        end else begin
            case (st)
                ST_IDLE: begin
                    if (!desc_rd_empty) st <= ST_WDESC;
                end

                ST_WDESC: begin
                    if (desc_rd_valid) begin
                        r_epoch  <= desc_rd_data[DESC_W-1     -: 16];
                        r_seq    <= desc_rd_data[DESC_W-17    -: 32];
                        r_len    <= desc_rd_data[SLOT_IDX_W   +: 12];
                        r_slot   <= desc_rd_data[SLOT_IDX_W-1 : 0];
                        r_idx    <= 12'd0;
                        r_bpos   <= 3'd0;
                        r_bufv   <= 1'b0;
                        r_issued <= 1'b0;
                        st       <= ST_STREAM;
                    end
                end

                ST_STREAM: begin
                    if (need_word) r_issued <= 1'b1;
                    if (ram_rd_valid) begin
                        r_wbuf   <= ram_rd_data;
                        r_bufv   <= 1'b1;
                        r_issued <= 1'b0;
                    end

                    if (e_tvalid && e_ready) begin
                        if (frame_done) begin
                            if (cnt_sent != 16'hFFFF) cnt_sent <= cnt_sent + 16'd1;
                            r_bufv <= 1'b0;
                            st     <= ST_IDLE;
                        end else begin
                            r_idx <= r_idx + 12'd1;
                            if (r_bpos == 3'd7) begin
                                r_bpos <= 3'd0;
                                r_bufv <= 1'b0;
                            end else begin
                                r_bpos <= r_bpos + 3'd1;
                            end
                        end
                    end
                end
                default: st <= ST_IDLE;
            endcase
        end
    end

endmodule

`default_nettype wire
