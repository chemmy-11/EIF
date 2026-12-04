// =============================================================================
// prj14_slot_in.v — 入口帧槽通道（字节写入 / 字读出）
// -----------------------------------------------------------------------------
// 为什么和 prj14_slot_pool 不同
//   record_tx 的槽接口是**字**接口（rtl/record_tx.v: 输出 ram_addr、输入 ram_rdata，
//   期望下一拍拿到数据，不能反压），不是字节流。所以入口通道的读侧必须直接暴露
//   「地址进 / 数据出一拍后」的读口，而不是字节流。写侧仍然是字节流（P2 分类器）。
//
// 结构
//   写侧（clk_wr，125 MHz 以太域）：字节流 → 每 8 字节打包成 64 位字 → frame_slot_ram
//                                    + 32 位空闲位图 + 跨域描述符发布
//   读侧（clk_rd，156.25 MHz Aurora 域）：弹描述符 → latch {slot,len,seq,epoch}
//                                    → 连续从该槽按 rd_addr 读字给 record_tx
//                                    → record_tx 的 done_pulse 触发槽回收
//
// 关键时序契约（与 frame_slot_ram 的实测一致，见 VERIFY_prj14_frame_slot_ram）
//   rd_addr 在上升沿 N 被采样 ⇒ rd_data 在沿 N 之后即为 mem[slot][rd_addr]，
//   调用方必须在采样沿之后取数据。record_tx 就是按「addr 一拍、data 下一拍」用的。
//
// 复用
//   写侧的打包与空闲位图沿用已验的 rtl/prj14_slot_pool.v（判据见
//   docs/VERIFY_prj14_slot_pool_2026-12-03.md），此处把字节读侧换成字读侧。
// =============================================================================
`default_nettype none

`include "prj14_pkg.vh"

module prj14_slot_in #(
    parameter integer SLOT_NUM    = `P14_SLOT_NUM,      // 32
    parameter integer SLOT_IDX_W  = `P14_SLOT_IDX_W,    // 5
    parameter integer WORD_ADDR_W = 8,                  // 256 字/槽
    parameter integer MAXLEN      = 2048
) (
    // ---------------- 写侧（clk_wr）----------------
    input  wire                       clk_wr,
    input  wire                       rst_wr,
    input  wire [7:0]                 s_tdata,
    input  wire                       s_tvalid,
    input  wire                       s_tlast,
    input  wire                       s_ok,          // 与 s_tlast 同拍
    input  wire [11:0]                s_len,         // 与 s_tlast 同拍
    input  wire [15:0]                epoch,
    output wire                       pub_event,
    output wire [2:0]                 reject_event,
    output reg  [15:0]                cnt_pub,
    output reg  [15:0]                cnt_drop_noslot,
    output reg  [15:0]                cnt_drop_bad,
    output reg  [15:0]                cnt_drop_len,
    output reg  [5:0]                 free_cnt,

    // ---------------- 读侧（clk_rd，服务 record_tx）----------------
    input  wire                       clk_rd,
    input  wire                       rst_rd,
    input  wire [WORD_ADDR_W-1:0]     rd_addr,       // record_tx 输出的字地址
    output wire [63:0]                rd_data,       // 采样沿之后有效（1 拍）
    output wire                       rd_valid,
    input  wire                       cons_done,     // record_tx 的 done_pulse
    output reg                        desc_avail,    // 有一帧待发
    output reg  [11:0]                cur_len,
    output reg  [31:0]                cur_seq,
    output reg  [15:0]                cur_epoch,
    output reg  [15:0]                cnt_sent
);

    localparam integer DESC_W = 16 + 32 + 12 + SLOT_IDX_W;

    // =========================================================================
    // 存储
    // =========================================================================
    wire                    ram_wr_en;
    wire [SLOT_IDX_W-1:0]   ram_wr_slot;
    wire [WORD_ADDR_W-1:0]  ram_wr_addr;
    wire [63:0]             ram_wr_data;
    wire                    ram_rd_en;      // 组合：与地址同拍
    wire [SLOT_IDX_W-1:0]   ram_rd_slot;    // 组合：当前描述符的槽
    wire [WORD_ADDR_W-1:0]  ram_rd_addr;    // 组合：record_tx 给的地址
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

    // 读口直通：frame_slot_ram 的 rd_data/rd_valid 已是 1 拍寄存，这里不再打拍，
    // 否则 record_tx 会看到 2 拍延迟。
    assign rd_data  = ram_rd_data;
    assign rd_valid = ram_rd_valid;

    // =========================================================================
    // 跨域描述符
    // =========================================================================
    wire                  desc_wr_en;
    wire [DESC_W-1:0]     desc_wr_data;
    wire                  desc_wr_full_unused;
    wire [DESC_W-1:0]     desc_rd_data;
    wire                  desc_rd_valid;
    wire                  desc_rd_empty;
    reg  [SLOT_IDX_W-1:0]      r_slot;      // 读侧当前槽（与写侧 cur_slot 必须分开！）
                                            // 注意位宽：漏写位宽会只剩最低位，
                                            // 表现为槽号 0,1,0,1,0 循环（踩过一次）
    reg                        desc_req;    // 已发起一次描述符读，等待数据

    prj14_cdc_fifo #(.WIDTH(DESC_W), .ADDR_W(5)) u_desc_fifo (
        .wr_clk  (clk_wr),
        .wr_rst  (rst_wr),
        .wr_en   (desc_wr_en),
        .wr_data (desc_wr_data),
        .wr_full (desc_wr_full_unused),
        .rd_clk  (clk_rd),
        .rd_rst  (rst_rd),
        .rd_en   (desc_req && !desc_avail),
        .rd_data (desc_rd_data),
        .rd_valid(desc_rd_valid),
        .rd_empty(desc_rd_empty)
    );

    // =========================================================================
    // 槽号回收（egress -> ingress）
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
    // 写侧（与 prj14_slot_pool 已验证的写侧同构）
    // =========================================================================
    reg  [SLOT_NUM-1:0]   free_mask;
    reg  [SLOT_IDX_W-1:0] cur_slot;
    reg                   have_slot;
    reg                   in_frame;
    reg  [11:0]           wr_byte;
    reg  [63:0]           wacc;
    reg                   overflow;
    reg  [31:0]           seq_cnt;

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

    wire start_fire    = s_tvalid && !in_frame;
    wire byte_fire     = s_tvalid && (start_fire || in_frame);
    wire alloc_now     = start_fire && can_alloc;
    wire [SLOT_IDX_W-1:0] slot_use = start_fire ? alloc_slot : cur_slot;
    wire have_slot_ok  = start_fire ? can_alloc : have_slot;

    wire [2:0]  bpos       = wr_byte[2:0];
    wire [63:0] wdata_next = wacc | ({56'd0, s_tdata} << {bpos, 3'b000});
    wire        wr_active  = byte_fire && have_slot_ok && !overflow;
    wire        wr_word    = wr_active && ((bpos == 3'd7) || s_tlast);

    // ---- 帧尾可能不带数据字节（2026-12-04 修）--------------------------------
    // prj14_p2_classify 在以太帧尾才给出 m_ok/m_len（m_ok 取决于 MAC 的 tuser
    // 与「实收字节数 == IPv4 总长」），而它只把 IPv4 包吐给下游、把以太填充静默
    // 丢掉。所以 IPv4 包比以太帧短时（短包必有填充），帧尾那一拍的 `s_tlast`
    // **没有** 对应的数据字节：旧代码要求 `s_tlast && s_tvalid` 才认帧尾，于是
    // 这类帧永远不结束，后面的帧被并入同一帧，静默丢光。
    // 实测证据：tb_prj14_dual MODE=0，300 帧注入只出 95 帧，缺的正好是带填充的
    // 短包（L=28..35，11/16），keep_frames=300 而 in_pub+drop_bad=95。
    // 修法：把「帧尾」与「本拍有数据字节」解耦，并在帧尾补发当前残字。
    wire        end_fire   = s_tlast && (byte_fire || in_frame);
    wire        flush_tail = s_tlast && !byte_fire && in_frame && have_slot_ok &&
                             !overflow && (bpos != 3'd0);

    assign ram_wr_en   = wr_word || flush_tail;
    assign ram_wr_slot = slot_use;
    assign ram_wr_addr = wr_byte[10:3];
    // 补发残字时只带已经收进来的字节，不要用 s_tdata 的残留值填高位
    assign ram_wr_data = flush_tail ? wacc : wdata_next;

    // 本拍没有数据字节时，已收字节数就是 wr_byte（wr_byte 指向"下一个要写的字节"）
    wire [11:0] len_final = byte_fire ? (wr_byte + 12'd1) : wr_byte;
    wire        len_ok    = (s_len == len_final) && (len_final >= 12'd20) &&
                            (len_final <= MAXLEN[11:0]);
    wire        pub_fire  = s_tlast && have_slot_ok && s_ok && !overflow && len_ok;

    assign pub_event = end_fire && pub_fire;
    assign reject_event[0] = end_fire && !have_slot_ok;
    assign reject_event[1] = end_fire && have_slot_ok && !pub_fire && (!s_ok || overflow);
    assign reject_event[2] = end_fire && have_slot_ok && !pub_fire && s_ok && !overflow;

    assign desc_wr_en   = pub_event;
    assign desc_wr_data = {epoch, seq_cnt, len_final, slot_use};

    wire reclaim_now  = s_tlast && have_slot_ok && !pub_fire;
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
            free_mask <= (free_mask & ~alloc_mask) | reclaim_mask | rel_mask;

            if (alloc_now && !(reclaim_now || rel_pop_fire)) begin
                if (free_cnt != 6'd0) free_cnt <= free_cnt - 6'd1;
            end else if (!alloc_now && (reclaim_now || rel_pop_fire)) begin
                if (free_cnt != SLOT_NUM[5:0]) free_cnt <= free_cnt + 6'd1;
            end

            if (start_fire) begin
                have_slot <= can_alloc;
                if (can_alloc) cur_slot <= alloc_slot;
            end

            if (byte_fire) begin
                if (bpos == 3'd7) wacc <= 64'd0;
                else              wacc <= wdata_next;
                wr_byte <= wr_byte + 12'd1;
                if (wr_byte == MAXLEN[11:0]) overflow <= 1'b1;
            end

            if (end_fire) begin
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
    // 读侧：弹描述符 → 字读口 → done 回收
    // =========================================================================
    // 地址与槽组合直通 RAM：rd_addr 在上升沿被采样 ⇒ rd_data 同沿之后有效（1 拍）
    // 读地址与使能同拍送到 RAM；record_tx 自身提前发出下一个字地址。
    assign ram_rd_en   = desc_avail;
    assign ram_rd_slot = r_slot;
    assign ram_rd_addr = desc_avail ? rd_addr : {WORD_ADDR_W{1'b0}};

    assign rel_wr_en   = cons_done && desc_avail;
    assign rel_wr_data = r_slot;

    always @(posedge clk_rd) begin
        if (rst_rd) begin
            desc_req    <= 1'b0;
            r_slot      <= {SLOT_IDX_W{1'b0}};
            desc_avail  <= 1'b0;
            cur_len     <= 12'd0;
            cur_seq     <= 32'd0;
            cur_epoch   <= 16'd0;
            cnt_sent    <= 16'd0;
        end else begin
            // ---- 描述符读取（无待发帧时发起，1 拍后拿到）----
            desc_req <= !desc_avail && !desc_req && !desc_rd_empty;
            if (desc_rd_valid) begin
                cur_epoch  <= desc_rd_data[DESC_W-1   -: 16];
                cur_seq    <= desc_rd_data[DESC_W-17  -: 32];
                cur_len    <= desc_rd_data[SLOT_IDX_W +: 12];
                r_slot     <= desc_rd_data[SLOT_IDX_W-1:0];
                desc_avail <= 1'b1;
                desc_req   <= 1'b0;
            end

            // ---- 字读口：有帧就连续读，地址由 record_tx 给 ----
            // 注意：地址必须**组合**送到 RAM（见模块底部的 assign），不能在这里打拍，
            // 否则 rd_addr → rd_data 变成 2 拍，直接破坏 record_tx 的 1 拍契约。
            // 这里只寄存读使能：desc_avail 是电平，起来一拍后 rd_en 恒高，
            // 保证 record_tx 开始取数时读口已经在工作。


            // ---- 完成回收 ----
            if (cons_done && desc_avail) begin
                desc_avail <= 1'b0;
                if (cnt_sent != 16'hFFFF) cnt_sent <= cnt_sent + 16'd1;
            end
        end
    end

endmodule

`default_nettype wire
