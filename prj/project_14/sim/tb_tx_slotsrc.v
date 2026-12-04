// =============================================================================
// tb_tx_slotsrc.v — record_tx 直接接 prj14_slot_in 的最小判定实验（2026-12-04）
// -----------------------------------------------------------------------------
// 目的：环回里 record_tx 跑 1029 拍不收尾，而 tb_record_path 里 8 用例全过。
// 差别只可能在"读源"。本测试台把变量降到最少：
//   · 单时钟域（不再有 125/156.25 两个域）
//   · 只有两个模块：prj14_slot_in + record_tx
//   · 唯一判据：一个 64 字节帧必须在 **11 拍**内发完并给出 done_pulse
// 通过 ⇒ 两者直连是可行的，环回的失败来自环回其它部分；
// 失败 ⇒ 接口语义不匹配被本实验独立复现，可以直接对着它改。
//
// 帧：len=64 ⇒ 记录 = 20 头 + 64 负载 + 4 CRC = 88 字节 = 11 个 64 位拍
// =============================================================================
`timescale 1ns/1ps

`include "prj14_pkg.vh"

module tb_tx_slotsrc;

    parameter integer MTRDY_MODE = 1;   // 0 = m_tready 恒 1；1 = 每隔 3 拍给 1 拍

    reg clk = 1'b0;
    always #3.2 clk = ~clk;          // 156.25 MHz
    reg rst = 1'b1;

    // ---- 入口字节流 ----
    reg  [7:0]  s_tdata;
    reg         s_tvalid, s_tlast, s_ok;
    reg  [11:0] s_len;
    wire [15:0] cnt_pub, cnt_sent, drop_ns, drop_bad, drop_len;
    wire [5:0]  free_cnt;

    wire [7:0]  rd_addr;
    wire [63:0] rd_data;
    wire        rd_valid;
    wire        cons_done;
    wire        desc_avail;
    wire [11:0] cur_len;
    wire [31:0] cur_seq;

    prj14_slot_in #(.SLOT_NUM(32),.SLOT_IDX_W(5),.WORD_ADDR_W(8),.MAXLEN(2048))
    u_in (
        .clk_wr(clk), .rst_wr(rst),
        .s_tdata(s_tdata), .s_tvalid(s_tvalid), .s_tlast(s_tlast),
        .s_ok(s_ok), .s_len(s_len), .epoch(16'h0001),
        .cnt_pub(cnt_pub), .cnt_drop_noslot(drop_ns), .cnt_drop_bad(drop_bad),
        .cnt_drop_len(drop_len), .free_cnt(free_cnt),
        .clk_rd(clk), .rst_rd(rst),
        .rd_addr(rd_addr), .rd_data(rd_data), .rd_valid(rd_valid),
        .cons_done(cons_done), .desc_avail(desc_avail),
        .cur_len(cur_len), .cur_seq(cur_seq), .cur_epoch(),
        .cnt_sent(cnt_sent)
    );

    // 变体开关：MTRDY_MODE=0 恒 1；=1 每 3 拍给 1 拍就绪
    reg  [1:0]  trdy_cnt = 2'd0;
    reg         tready_i = 1'b1;
    always @(posedge clk) begin
        if (MTRDY_MODE == 0) begin
            tready_i <= 1'b1;
        end else begin
            trdy_cnt <= trdy_cnt + 2'd1;
            tready_i <= (trdy_cnt == 2'd0);
        end
    end

    wire        rx_s_tready;      // 必须在使用（L84）之前声明
    reg         send_req;
    wire [63:0] m_tdata;
    wire        m_tvalid, m_tlast;
    wire [7:0]  m_tkeep;
    wire        busy, done;

    // 二分开关：USE_SLOT_SRC=0 用普通数组（与 tb_record_path 一致），=1 用 slot_in
    localparam integer USE_SLOT_SRC = 0;
    reg  [63:0] pram [0:255];
    wire [63:0] rd_data_use = USE_SLOT_SRC ? rd_data : pram[rd_addr];

    // 端口位宽必须匹配：cur_len 是 12 位，而 record_tx.req_len 是 16 位。
    // 直接把 12 位接上去时，形式端口的高 4 位是**未连接**（Z），不是零扩展 ——
    // 于是 req_len = 4'bz_000001000000，total_bytes = 20 + req_len = x，
    // last_total 永假、m_tlast 永不拉高、记录永不结束。
    // 实测症状（STATUS §64）：total=x、len_q=Z、byte_idx 跑到 296。
    wire [15:0] cur_len16 = {4'd0, cur_len};

    record_tx #(.SLOT_WORD_ADDR_W(8)) u_tx (
        .clk(clk), .rst(rst),
        .send_req(send_req), .req_type(`P14_TYPE_DATA), .req_slot(5'd0),
        .req_len(cur_len16), .req_seq(cur_seq), .req_session(32'h000000AA),
        .req_config_id(16'hA55A), .req_role(1'b0), .cap_word(64'd0),
        .ram_addr(rd_addr), .ram_rdata(rd_data_use),
        .m_tdata(m_tdata), .m_tvalid(m_tvalid), .m_tready(rx_s_tready),
        .m_tlast(m_tlast), .m_tkeep(m_tkeep),
        .busy(busy), .done_pulse(done)
    );

    // ---- 真实 sink：record_rx（与已通过基线一致），m_tready 取它的 s_tready ----
    wire [7:0]  rxw_addr;
    wire [63:0] rxw_data;
    wire        rxw_we;
    wire        rx_pub_valid, rx_err_pulse;
    wire [31:0] rx_pub_seq, rx_pub_sess;
    wire [4:0]  rx_pub_slot;
    wire [15:0] rx_pub_len;
    wire [7:0]  rx_pub_type;
    wire [3:0]  rx_err_code;
    reg  [63:0] rxram [0:255];

    record_rx #(.SLOT_WORD_ADDR_W(8)) u_rx (
        .clk(clk), .rst(rst),
        .s_tdata(m_tdata), .s_tvalid(m_tvalid), .s_tready(rx_s_tready),
        .s_tlast(m_tlast), .s_tkeep(m_tkeep),
        .rx_slot(5'd0), .slot_avail(1'b1),
        .cur_session(32'h000000AA), .sess_chk_en(1'b1),
        .ram_addr(rxw_addr), .ram_wdata(rxw_data), .ram_we(rxw_we),
        .pub_valid(rx_pub_valid), .pub_slot(rx_pub_slot), .pub_session(rx_pub_sess),
        .pub_len(rx_pub_len), .pub_seq(rx_pub_seq), .pub_type(rx_pub_type),
        .err_pulse(rx_err_pulse), .err_code(rx_err_code)
    );
    always @(posedge clk) if (rxw_we) rxram[rxw_addr] <= rxw_data;

    integer rx_pub_cnt = 0;
    integer rx_err_cnt = 0;
    always @(posedge clk) begin
        if (rx_pub_valid) rx_pub_cnt = rx_pub_cnt + 1;
        if (rx_err_pulse) rx_err_cnt = rx_err_cnt + 1;
    end

    // ---- 计数发出来的拍 ----
    integer beats = 0;
    reg     got_done = 1'b0;
    reg     saw_tlast = 1'b0;
    always @(posedge clk) begin
        if (m_tvalid) begin
            beats = beats + 1;
            if (m_tlast === 1'b1) saw_tlast <= 1'b1;
        end
        if (done) got_done <= 1'b1;
    end

    function [7:0] pat(input integer i);
        begin pat = (i * 31 + 8'h5A) & 8'hFF; end
    endfunction

    integer k, wd;
    reg [63:0] first_beat;
    reg        first_taken = 1'b0;
    always @(posedge clk) if (m_tvalid && !first_taken) begin first_beat <= m_tdata; first_taken <= 1'b1; end

    initial begin
        $display("=== tb_tx_slotsrc start ===");
        s_tdata=0; s_tvalid=0; s_tlast=0; s_ok=0; s_len=0; send_req=0;
        repeat (8) @(negedge clk);
        rst = 1'b0;
        repeat (6) @(negedge clk);

        // 写一个 64 字节帧
        for (k = 0; k < 64; k = k + 1) begin
            s_tvalid = 1'b1; s_tdata = pat(k);
            s_tlast = (k == 63); s_ok = 1'b1;
            if (k == 63) s_len = 12'd64;
            @(negedge clk);
        end
        s_tvalid = 1'b0; s_tlast = 1'b0; s_ok = 1'b0; s_len = 12'd0;
        repeat (4) @(negedge clk);
        $display("[INFO] after write: cnt_pub=%0d desc_avail=%b cur_len=%0d free=%0d",
                 cnt_pub, desc_avail, cur_len, free_cnt);

        // 预填普通数组：64 字节负载 => 8 个 64 位字
        for (k = 0; k < 8; k = k + 1) begin
            pram[k] = { pat(k*8+7), pat(k*8+6), pat(k*8+5), pat(k*8+4),
                        pat(k*8+3), pat(k*8+2), pat(k*8+1), pat(k*8+0) };
        end

        // 等描述符真的弹出（desc_avail=1）再发请求。
        // 第一版没等，于是 req_len 采到 0，测的其实是"控制记录"路径而非本用例。
        wd = 0;
        while (!desc_avail && wd < 400) begin @(negedge clk); wd = wd + 1; end
        $display("[INFO] before send: desc_avail=%b cur_len=%0d", desc_avail, cur_len);
        @(negedge clk);
        send_req = 1'b1;
        @(negedge clk);
        send_req = 1'b0;

        // 等 done 或超时
        wd = 0;
        while (!got_done && wd < 400) begin @(negedge clk); wd = wd + 1; end
        repeat (4) @(negedge clk);

        $display("[INFO] beats=%0d done=%b tlast=%b first=%016X rx_pub=%0d rx_err_cnt=%0d code=%0d",
                 beats, got_done, saw_tlast, first_beat, rx_pub_cnt, rx_err_cnt, rx_err_code);
        $display("[DIAG] out_pending=%b all_done=%b rx_s_tready=%b can_take=%b byte_idx=%0d total=%0d",
                 u_tx.out_pending, u_tx.all_done, rx_s_tready, u_tx.can_take,
                 u_tx.byte_idx, u_tx.total_bytes);
        if (beats == 11 && got_done && saw_tlast) $display("TEST_PASS cases=1");
        else                                       $display("TEST_FAIL beats=%0d done=%b tlast=%b", beats, got_done, saw_tlast);
        $finish;
    end
endmodule
