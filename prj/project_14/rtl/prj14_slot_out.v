// =============================================================================
// prj14_slot_out.v — 出口帧槽通道（字写入 / 字节读出）
// -----------------------------------------------------------------------------
// 方向与 prj14_slot_in 相反：record_rx 用**字**写口（ram_addr/ram_wdata/ram_we）
// 把解出的记录写进槽并发布 {slot,len,seq,type}；MAC TX 需要**字节流**。
//
// 槽的分配方式：**预保留一个槽**
//   record_rx 从首个负载拍开始需要稳定的 rx_slot。本模块预先占住一个槽
//   （res_slot），在 pub_valid 时把它交给 DATA 描述符或归还控制记录，
//   再预留下一槽；有预留槽时空闲位图不含它，所以空载 free_cnt 为 31。
//
// 控制记录的处理（关键）
//   控制记录（HELLO/CREDIT/ACK/BYE）绝不能送到以太网。顶层用 pub_push 分流：
//     pub_push=1 → DATA，推描述符给字节读侧
//     pub_push=0 → 控制记录，**就地回收**槽，并把这条记录的**首字**通过
//                  ctl_word/ctl_valid 交给会话模块
//   为什么抓首字就够了：HELLO 的负载只有 8 字节，正好是一个 64 位字；
//   这样会话模块不需要再抢槽 RAM 的读口。
//
// 读侧（MAC TX 侧）：首字从 RAM 取出后，帧内预取下一字、连续发字节。
//   末字节被 m_tready 接收那一拍释放槽。
// =============================================================================
`default_nettype none

`include "prj14_pkg.vh"

module prj14_slot_out #(
    parameter integer SLOT_NUM    = `P14_SLOT_NUM,
    parameter integer SLOT_IDX_W  = `P14_SLOT_IDX_W,
    parameter integer WORD_ADDR_W = 8,
    parameter integer MAXLEN      = 2048
) (
    // ---------------- 写侧：record_rx（Aurora 域）----------------
    input  wire                       clk_wr,
    input  wire                       rst_wr,
    input  wire [WORD_ADDR_W-1:0]     w_addr,
    input  wire [63:0]                w_data,
    input  wire                       w_we,
    input  wire                       pub_valid,
    input  wire [11:0]                pub_len,
    input  wire [31:0]                pub_seq,
    input  wire [15:0]                pub_epoch,
    input  wire                       pub_push,       // 1 = DATA 送以太网；0 = 控制记录
    output wire                       slot_avail,     // 给 record_rx
    output wire [SLOT_IDX_W-1:0]      rx_slot,        // 给 record_rx（稳定）
    output wire                      pub_event,
    output wire                      no_slot_event,
    output reg  [63:0]                ctl_word,       // 控制记录首字
    output reg                        ctl_valid,      // 单拍
    output reg  [15:0]                cnt_pub,
    output reg  [15:0]                cnt_ctl,
    output reg  [15:0]                cnt_drop_noslot,
    output reg  [5:0]                 free_cnt,

    // ---------------- 信用（契约 §2：CREDIT.seq 是**累计**空槽数）----------------
    // cnt_grant = 授予对端的累计空槽数：
    //   grant_base（握手上升沿）把基线重装成当前 free_cnt（= 对端此刻能占用的槽数），
    //   之后每回收一个槽 +1。对端用 `cnt_grant - 已发 DATA 条数` 得到剩余信用，
    //   归零即停发。旧版父模块直接发 free_cnt 电平，收到侧又只接受单调增的值，
    //   于是空槽数下降时旧的大值被永久保留（信用只增不减）。
    input  wire                       grant_base,     // 单拍：重装基线（clk_wr 域）
    input  wire                       grant_rst,      // 电平：清零（未握手时）
    output reg  [31:0]                cnt_grant,

    // ---------------- 读侧：MAC TX（以太域，125 MHz）----------------
    input  wire                       clk_rd,
    input  wire                       rst_rd,
    output wire                       m_tvalid,
    output wire [7:0]                 m_tdata,
    output wire                       m_tlast,
    input  wire                       m_tready,
    output wire [11:0]                m_len,
    output wire [31:0]                m_seq,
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
    // 跨域描述符（写侧 -> 读侧）与槽回收（读侧 -> 写侧）
    // =========================================================================
    wire                  desc_wr_en;
    wire [DESC_W-1:0]     desc_wr_data;
    wire                  desc_wr_full_unused;
    wire                  desc_rd_en;
    wire [DESC_W-1:0]     desc_rd_data;
    wire                  desc_rd_valid;
    wire                  desc_rd_empty;

    prj14_cdc_fifo #(.WIDTH(DESC_W), .ADDR_W(5)) u_desc_fifo (
        .wr_clk  (clk_wr), .wr_rst (rst_wr),
        .wr_en   (desc_wr_en), .wr_data(desc_wr_data), .wr_full(desc_wr_full_unused),
        .rd_clk  (clk_rd), .rd_rst (rst_rd),
        .rd_en   (desc_rd_en), .rd_data(desc_rd_data), .rd_valid(desc_rd_valid),
        .rd_empty(desc_rd_empty)
    );

    wire                  rel_wr_en;
    wire [SLOT_IDX_W-1:0] rel_wr_data;
    wire                  rel_wr_full_unused;
    wire                  rel_rd_en;
    wire [SLOT_IDX_W-1:0] rel_rd_data;
    wire                  rel_rd_valid;
    wire                  rel_rd_empty;

    prj14_cdc_fifo #(.WIDTH(SLOT_IDX_W), .ADDR_W(5)) u_rel_fifo (
        .wr_clk  (clk_rd), .wr_rst (rst_rd),
        .wr_en   (rel_wr_en), .wr_data(rel_wr_data), .wr_full(rel_wr_full_unused),
        .rd_clk  (clk_wr), .rd_rst (rst_wr),
        .rd_en   (rel_rd_en), .rd_data(rel_rd_data), .rd_valid(rel_rd_valid),
        .rd_empty(rel_rd_empty)
    );

    // =========================================================================
    // 写侧：预保留槽 + 字写口直通 + 发布分流
    // =========================================================================
    reg  [SLOT_NUM-1:0]   free_mask;
    reg  [SLOT_IDX_W-1:0] res_slot;
    reg                   res_valid;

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
    wire                  acquire    = !res_valid && can_alloc;

    assign slot_avail = res_valid;
    assign rx_slot    = res_slot;

    // 字写口直通（record_rx 只会在有槽时写）
    assign ram_wr_en   = w_we && res_valid;
    assign ram_wr_slot = res_slot;
    assign ram_wr_addr = w_addr;
    assign ram_wr_data = w_data;

    // 首字捕获（控制记录 = HELLO 的 8 字节负载）
    wire cap_first = w_we && res_valid && (w_addr == {WORD_ADDR_W{1'b0}});

    // 发布分流
    wire pub_data = pub_valid &&  pub_push && res_valid;
    wire pub_ctl  = pub_valid && !pub_push && res_valid;
    wire pub_lost = pub_valid && !res_valid;

    assign pub_event = pub_data;
    assign no_slot_event = pub_lost;
    assign desc_wr_en   = pub_data;
    assign desc_wr_data = {pub_epoch, pub_seq, pub_len, res_slot};

    wire rel_pop_fire = rel_rd_valid;

    wire [SLOT_NUM-1:0] acq_mask   = acquire      ? ({{(SLOT_NUM-1){1'b0}}, 1'b1} << alloc_slot)  : {SLOT_NUM{1'b0}};
    wire [SLOT_NUM-1:0] ctl_mask   = pub_ctl      ? ({{(SLOT_NUM-1){1'b0}}, 1'b1} << res_slot)    : {SLOT_NUM{1'b0}};
    wire [SLOT_NUM-1:0] rel_mask   = rel_pop_fire ? ({{(SLOT_NUM-1){1'b0}}, 1'b1} << rel_rd_data) : {SLOT_NUM{1'b0}};

    assign rel_rd_en = !rel_rd_empty && !acquire;

    always @(posedge clk_wr) begin
        if (rst_wr) begin
            free_mask      <= {SLOT_NUM{1'b1}};
            free_cnt       <= SLOT_NUM[5:0];
            res_slot       <= {SLOT_IDX_W{1'b0}};
            res_valid      <= 1'b0;
            ctl_word       <= 64'd0;
            ctl_valid      <= 1'b0;
            cnt_pub        <= 16'd0;
            cnt_ctl        <= 16'd0;
            cnt_drop_noslot<= 16'd0;
            cnt_grant      <= 32'd0;
        end else begin
            ctl_valid <= 1'b0;
            free_mask <= (free_mask & ~acq_mask) | ctl_mask | rel_mask;

            // ---- 累计授予对端的空槽数（契约 §2 CREDIT 为累计值）----
            // 只有 DATA 槽的回收才算一次授予：控制记录就地回收，不改变对端可用额度。
            if (grant_rst) begin
                cnt_grant <= 32'd0;
            end else if (grant_base) begin
                // 基线 = 此刻空闲槽数（不含本模块预留的那一个）；
                // 同拍若正好回收一个槽，free_cnt 还没把这一拍算进去，补 +1。
                cnt_grant <= {26'd0, free_cnt} + (rel_pop_fire ? 32'd1 : 32'd0);
            end else if (rel_pop_fire) begin
                cnt_grant <= cnt_grant + 32'd1;
            end

            if (acquire && !(pub_ctl || rel_pop_fire)) begin
                if (free_cnt != 6'd0) free_cnt <= free_cnt - 6'd1;
            end else if (!acquire && (pub_ctl || rel_pop_fire)) begin
                if (free_cnt != SLOT_NUM[5:0]) free_cnt <= free_cnt + 6'd1;
            end

            if (acquire) begin
                res_slot  <= alloc_slot;
                res_valid <= 1'b1;
            end

            if (cap_first) ctl_word <= w_data;

            if (pub_data) begin
                res_valid <= 1'b0;                  // 让出预留（槽本身由读侧释放）
                if (cnt_pub != 16'hFFFF) cnt_pub <= cnt_pub + 16'd1;
            end else if (pub_ctl) begin
                res_valid <= 1'b0;                  // 控制记录就地回收
                ctl_valid <= 1'b1;
                if (cnt_ctl != 16'hFFFF) cnt_ctl <= cnt_ctl + 16'd1;
            end else if (pub_lost) begin
                if (cnt_drop_noslot != 16'hFFFF) cnt_drop_noslot <= cnt_drop_noslot + 16'd1;
            end
        end
    end

    // =========================================================================
    // 读侧：字节流（与 prj14_slot_pool 已验证的读侧同构）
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

    assign desc_rd_en = (st == ST_IDLE) && !desc_rd_empty;
    assign m_tvalid   = (st == ST_STREAM) && r_bufv;
    assign m_tdata    = r_wbuf[{r_bpos, 3'b000} +: 8];
    assign m_tlast    = m_tvalid && (r_idx == r_len - 12'd1);
    assign m_len      = r_len;
    assign m_seq      = r_seq;

    wire transfer   = m_tvalid && m_tready;
    wire frame_done = transfer && m_tlast;
    wire first_word = (st == ST_STREAM) && !r_bufv && !r_issued;
    // Capture the next word in the RAM's registered output when byte 6
    // transfers. Byte 7 then swaps it in without a valid gap. If byte 7
    // stalls, the RAM holds the prefetched word until the transfer.
    wire prefetch = transfer && r_bpos == 3'd6 && (r_idx + 12'd2 < r_len);

    assign ram_rd_en   = first_word || prefetch;
    assign ram_rd_slot = r_slot;
    assign ram_rd_addr = r_idx[3 +: WORD_ADDR_W] + {{(WORD_ADDR_W-1){1'b0}}, prefetch};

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
                        r_epoch  <= desc_rd_data[DESC_W-1    -: 16];
                        r_seq    <= desc_rd_data[DESC_W-17   -: 32];
                        r_len    <= desc_rd_data[SLOT_IDX_W  +: 12];
                        r_slot   <= desc_rd_data[SLOT_IDX_W-1: 0];
                        r_idx    <= 12'd0;
                        r_bpos   <= 3'd0;
                        r_bufv   <= 1'b0;
                        r_issued <= 1'b0;
                        st       <= ST_STREAM;
                    end
                end
                ST_STREAM: begin
                    if (first_word) r_issued <= 1'b1;
                    if (r_issued && ram_rd_valid) begin
                        r_wbuf   <= ram_rd_data;
                        r_bufv   <= 1'b1;
                        r_issued <= 1'b0;
                    end
                    if (transfer) begin
                        if (frame_done) begin
                            if (cnt_sent != 16'hFFFF) cnt_sent <= cnt_sent + 16'd1;
                            r_bufv <= 1'b0;
                            st     <= ST_IDLE;
                        end else begin
                            r_idx <= r_idx + 12'd1;
                            if (r_bpos == 3'd7) begin
                                r_bpos <= 3'd0;
                                r_wbuf <= ram_rd_data;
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
