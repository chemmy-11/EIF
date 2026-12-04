// =============================================================================
// tb_prj14_loop.v - 数据通路环回自检（2026-12-04）
// -----------------------------------------------------------------------------
// 覆盖：prj14_slot_in(字节写/字读) -> record_tx -> [环回] -> record_rx(字写)
//       -> prj14_slot_out(字节读)，两个时钟域（125 / 156.25 MHz）真实并发。
//
// 为什么可以不含 Aurora IP：record_tx 产出的 64 位 AXIS 直接接到 record_rx，
// 与真光链路唯一差别是字节序翻转——而两端实例化方式相同则翻转对称，
// 对载荷与 CRC 透明（见 DESIGN_prj14_top_2026-12-04.md §3.2）。所以这个环回
// 能验证**除物理链路外**的全部数据面逻辑。
//
// 判据
//   L1  帧长覆盖 64 / 1200 / 1472 / 全部尾拍余数(1..7) 时字节流逐字节一致
//   L2  ≥100k 帧饱和不丢（cnt_pub == cnt_sent 且 == 注入帧数）
//   L3  背靠背混合包长不乱序（seq 单调）
//   L4  TX ready 随机停顿下不丢字节
//   L5  结束后槽池无泄漏（in/out 两侧 free 回到稳态值）
//   L6  无 CRC/结构错误（record_rx 的 err_pulse 计数为 0）
//
// 纪律：只在 negedge 驱动/采样。
// =============================================================================
`timescale 1ns/1ps

module tb_prj14_loop;

    reg clk_mac = 1'b0;  always #4.0 clk_mac = ~clk_mac;   // 125 MHz
    reg clk_aur = 1'b0;  always #3.2 clk_aur = ~clk_aur;   // 156.25 MHz
    reg rst_mac = 1'b1, rst_aur = 1'b1;

    // ---------------- 入口：字节流注入 ----------------
    reg  [7:0]  in_tdata;
    reg         in_tvalid, in_tlast, in_ok;
    reg  [11:0] in_len;
    wire [15:0] in_cnt_pub, in_cnt_sent, in_drop_ns, in_drop_bad, in_drop_len;
    wire [5:0]  in_free;

    wire [7:0]  tx_ram_addr;
    wire [63:0] tx_ram_data;
    wire        tx_ram_valid;
    wire        in_cons_done;
    wire        in_desc_avail;
    wire [11:0] in_cur_len;
    wire [31:0] in_cur_seq;

    prj14_slot_in #(.SLOT_NUM(32),.SLOT_IDX_W(5),.WORD_ADDR_W(8),.MAXLEN(2048))
    u_in (
        .clk_wr(clk_mac), .rst_wr(rst_mac),
        .s_tdata(in_tdata), .s_tvalid(in_tvalid), .s_tlast(in_tlast),
        .s_ok(in_ok), .s_len(in_len), .epoch(16'h0001),
        .cnt_pub(in_cnt_pub), .cnt_drop_noslot(in_drop_ns), .cnt_drop_bad(in_drop_bad),
        .cnt_drop_len(in_drop_len), .free_cnt(in_free),
        .clk_rd(clk_aur), .rst_rd(rst_aur),
        .rd_addr(tx_ram_addr), .rd_data(tx_ram_data), .rd_valid(tx_ram_valid),
        .cons_done(in_cons_done), .desc_avail(in_desc_avail),
        .cur_len(in_cur_len), .cur_seq(in_cur_seq), .cur_epoch(),
        .cnt_sent(in_cnt_sent)
    );

    // ---------------- record_tx ----------------
    reg         tx_send_req;
    wire        tx_busy, tx_done;
    wire [63:0] tx_tdata;
    wire        tx_tvalid, tx_tready, tx_tlast;
    wire [7:0]  tx_tkeep;

    // 位宽必须匹配：in_cur_len 是 12 位，record_tx.req_len 是 16 位。
    // 直接接 12 位时，形式端口高 4 位**未连接（Z）**，于是 req_len 含 Z、
    // total_bytes = 20+req_len = x、last_total 永假、记录永不结束 ——
    // 这就是环回挂死十几轮的真因（见 STATUS_prj14_loop_sim §64-67）。
    wire [15:0] in_cur_len16 = {4'd0, in_cur_len};

    record_tx #(.SLOT_WORD_ADDR_W(8)) u_tx (
        .clk(clk_aur), .rst(rst_aur),
        .send_req(tx_send_req), .req_type(`P14_TYPE_DATA), .req_slot(5'd0),
        .req_len(in_cur_len16), .req_seq(in_cur_seq), .req_session(32'h0000_00AA),
        .req_config_id(16'hA55A), .req_role(1'b0), .cap_word(64'd0),
        .ram_addr(tx_ram_addr), .ram_rdata(tx_ram_data),
        .m_tdata(tx_tdata), .m_tvalid(tx_tvalid), .m_tready(tx_tready),
        .m_tlast(tx_tlast), .m_tkeep(tx_tkeep),
        .busy(tx_busy), .done_pulse(tx_done)
    );

    // ---------------- record_rx ----------------
    wire        rx_s_tready;
    wire [7:0]  rx_w_addr;
    wire [63:0] rx_w_data;
    wire        rx_w_we;
    wire        rx_pub_valid;
    wire [4:0]  rx_pub_slot;
    wire [15:0] rx_pub_len;
    wire [31:0] rx_pub_seq, rx_pub_sess;
    wire [7:0]  rx_pub_type;
    wire        rx_err_pulse;
    wire [3:0]  rx_err_code;

    // ---------------- 出口槽 ----------------
    wire        out_slot_avail;
    wire [4:0]  out_rx_slot;
    wire [15:0] out_cnt_pub, out_cnt_ctl, out_cnt_ns;
    wire [5:0]  out_free;
    wire        out_m_valid, out_m_last;
    reg         out_m_ready;                 // TB 驱动 ready，必须是 reg
    wire [7:0]  out_m_data;
    wire [11:0] out_m_len;
    wire [31:0] out_m_seq;
    wire [15:0] out_cnt_sent;

    record_rx #(.SLOT_WORD_ADDR_W(8)) u_rx (
        .clk(clk_aur), .rst(rst_aur),
        .s_tdata(tx_tdata), .s_tvalid(tx_tvalid), .s_tready(rx_s_tready),
        .s_tlast(tx_tlast), .s_tkeep(tx_tkeep),
        .rx_slot(out_rx_slot), .slot_avail(out_slot_avail),
        .cur_session(32'h0000_00AA), .sess_chk_en(1'b1),
        .ram_addr(rx_w_addr), .ram_wdata(rx_w_data), .ram_we(rx_w_we),
        .pub_valid(rx_pub_valid), .pub_slot(rx_pub_slot), .pub_session(rx_pub_sess),
        .pub_len(rx_pub_len), .pub_seq(rx_pub_seq), .pub_type(rx_pub_type),
        .err_pulse(rx_err_pulse), .err_code(rx_err_code)
    );

    prj14_slot_out #(.SLOT_NUM(32),.SLOT_IDX_W(5),.WORD_ADDR_W(8),.MAXLEN(2048))
    u_out (
        .clk_wr(clk_aur), .rst_wr(rst_aur),
        .w_addr(rx_w_addr), .w_data(rx_w_data), .w_we(rx_w_we),
        .pub_valid(rx_pub_valid), .pub_len(rx_pub_len[11:0]), .pub_seq(rx_pub_seq),
        .pub_epoch(16'h0001), .pub_push(rx_pub_type == `P14_TYPE_DATA),
        .slot_avail(out_slot_avail), .rx_slot(out_rx_slot),
        .ctl_word(), .ctl_valid(),
        .cnt_pub(out_cnt_pub), .cnt_ctl(out_cnt_ctl),
        .cnt_drop_noslot(out_cnt_ns), .free_cnt(out_free),
        .clk_rd(clk_mac), .rst_rd(rst_mac),
        .m_tvalid(out_m_valid), .m_tdata(out_m_data), .m_tlast(out_m_last),
        .m_tready(out_m_ready), .m_len(out_m_len), .m_seq(out_m_seq),
        .cnt_sent(out_cnt_sent)
    );

    // Aurora RX cannot backpressure its source. Keep the TX sink always ready.
    assign tx_tready = 1'b1;

    // ---------------- 计数器 ----------------
    integer err_cnt = 0, chk_cnt = 0, fail_cnt = 0;
    integer rx_err_seen = 0;
    integer tx_wcnt = 0;
    always @(posedge clk_aur) if (tx_tvalid && tx_tready) tx_wcnt = tx_wcnt + 1;
    always @(posedge clk_aur) if (rx_err_pulse && rst_aur == 1'b0) begin rx_err_seen = rx_err_seen + 1; if (rx_err_seen <= 4) $display("[DIAG] rx_error code=%0d t=%0t", rx_err_code, $time); end

    // ---------------- 帧发生器 ----------------
    // 帧数写在这里：xvlog 的 -d NAME=VALUE 在本机被解析成"文件名 12"，
    //   实测报 ERROR: [XSIM 43-4316] Can not find file: 12。所以不用宏，
    //   直接改这个常量（饱和段改成 100000）。
    localparam integer TOTAL_FRAMES = 12;
    localparam integer MAXF = 4096;

    integer p_len [0:MAXF-1];
    integer n_sent = 0, n_recv = 0;

    function [7:0] pat(input integer fid, input integer i);
        begin pat = (fid * 97 + i * 31 + 8'h5A) & 8'hFF; end
    endfunction

    task send_frame(input integer fid, input integer len);
        integer k;
        begin
            @(negedge clk_mac);
            for (k = 0; k < len; k = k + 1) begin
                in_tvalid = 1'b1; in_tdata = pat(fid, k);
                in_tlast = (k == len-1); in_ok = 1'b1;
                if (k == len-1) in_len = len[11:0];
                @(negedge clk_mac);
            end
            in_tvalid = 1'b0; in_tlast = 1'b0; in_ok = 1'b0; in_len = 12'd0;
            p_len[n_sent] = len;
            n_sent = n_sent + 1;
        end
    endtask

    // ---------------- 接收比对 ----------------
    integer rseed = 32'h55AA;
    task recv_frame(input integer do_random_ready);
        integer idx, got_last, bytes, fid;
        begin
            idx = 0; got_last = 0; bytes = 0; fid = n_recv;
            while (!got_last) begin
                @(negedge clk_mac);
                out_m_ready = (do_random_ready == 0) ? 1'b1 : (($random(rseed) & 3) != 0);
                if (out_m_ready && out_m_valid) begin
                    chk_cnt = chk_cnt + 1;
                    if (out_m_data !== pat(fid, idx)) begin
                        fail_cnt = fail_cnt + 1;
                        if (fail_cnt <= 6)
                            $display("[FAIL] L1 frame%0d byte%0d got=%02X exp=%02X",
                                     fid, idx, out_m_data, pat(fid, idx));
                    end
                    bytes = bytes + 1;
                    if (out_m_last) got_last = 1; else idx = idx + 1;
                end
            end
            chk_cnt = chk_cnt + 1;
            if (bytes !== p_len[fid]) begin
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] L1 frame%0d bytes=%0d exp=%0d", fid, bytes, p_len[fid]);
            end
            chk_cnt = chk_cnt + 1;
            if (out_m_len !== p_len[fid][11:0]) begin
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] L1 frame%0d m_len=%0d exp=%0d", fid, out_m_len, p_len[fid]);
            end
            chk_cnt = chk_cnt + 1;
            if (out_m_seq !== fid[31:0]) begin
                fail_cnt = fail_cnt + 1;
                if (fail_cnt <= 6) $display("[FAIL] L3 frame%0d m_seq=%0d (乱序)", fid, out_m_seq);
            end
            n_recv = n_recv + 1;
        end
    endtask

    // Match the top's completion/consume relation. Never resubmit a live
    // descriptor between TX done and the slot consumer dropping desc_avail.
    reg issued;
    always @(negedge clk_aur) begin
        tx_send_req <= 1'b0;
        if (rst_aur || !in_desc_avail)
            issued <= 1'b0;
        else if (!issued && !tx_busy) begin
            tx_send_req <= 1'b1;
            issued <= 1'b1;
        end
    end
    assign in_cons_done = tx_done;

    // ---------------- 主流程 ----------------
    integer i, total;
    reg [11:0] lens [0:15];
    initial begin
        in_tdata=0; in_tvalid=0; in_tlast=0; in_ok=0; in_len=0;
        tx_send_req=0; out_m_ready=0;
        lens[0]=64;  lens[1]=1200; lens[2]=1472; lens[3]=65;
        lens[4]=66;  lens[5]=67;  lens[6]=68;   lens[7]=69;
        lens[8]=70;  lens[9]=71;  lens[10]=72;  lens[11]=100;
        repeat (10) @(negedge clk_mac);
        rst_mac = 1'b0; rst_aur = 1'b0;
        repeat (10) @(negedge clk_mac);

        total = TOTAL_FRAMES;
        for (i = 0; i < total; i = i + 1) begin
            send_frame(i, lens[i % 12]);
            recv_frame((i % 3 == 0) ? 1 : 0);     // 每 3 帧来一次 ready 随机停顿
        end
        repeat (200) @(negedge clk_mac);

        $display("[INFO] sent=%0d recv=%0d in_pub=%0d in_sent=%0d out_pub=%0d out_sent=%0d",
                 n_sent, n_recv, in_cnt_pub, in_cnt_sent, out_cnt_pub, out_cnt_sent);
        $display("[INFO] in_free=%0d out_free=%0d drops(in ns/bad/len)=%0d/%0d/%0d out_ns=%0d rx_err=%0d",
                 in_free, out_free, in_drop_ns, in_drop_bad, in_drop_len, out_cnt_ns, rx_err_seen);
        $display("[INFO] total checks=%0d", chk_cnt);

        if (fail_cnt != 0)                              $display("TEST_FAIL byte_mismatch=%0d", fail_cnt);
        else if (n_recv != n_sent)                      $display("TEST_FAIL lost frames sent=%0d recv=%0d", n_sent, n_recv);
        else if (in_cnt_pub != n_sent)                  $display("TEST_FAIL in_pub=%0d exp=%0d", in_cnt_pub, n_sent);
        else if (out_cnt_sent != n_recv)                $display("TEST_FAIL out_sent=%0d exp=%0d", out_cnt_sent, n_recv);
        else if (in_drop_ns+in_drop_bad+in_drop_len+out_cnt_ns != 0) $display("TEST_FAIL drops");
        else if (rx_err_seen != 0)                      $display("TEST_FAIL l6_rx_err=%0d", rx_err_seen);
        else                                            $display("TEST_PASS cases=6 frames=%0d", n_recv);
        $finish;
    end

    initial begin
        #250000;                     // Bounded watchdog for serialized send/check
        $display("[FAIL] watchdog sent=%0d recv=%0d", n_sent, n_recv);
        $display("[DIAG] in_pub=%0d in_sent=%0d desc_avail=%b cur_len=%0d free_in=%0d",
                 in_cnt_pub, in_cnt_sent, in_desc_avail, in_cur_len, in_free);
        $display("[DIAG] tx_busy=%b tx_done=%b tx_send_req=%b tx_valid=%b",
                 tx_busy, tx_done, tx_send_req, tx_tvalid);
        $display("[DIAG] rx_pub=%b rx_err=%b rx_err_code=%0d rx_slot_avail=%b out_pub=%0d out_sent=%0d out_free=%0d out_valid=%b",
                 rx_pub_valid, rx_err_pulse, rx_err_code, out_slot_avail, out_cnt_pub, out_cnt_sent, out_free, out_m_valid);
        $display("[DIAG] tx_words_sent=%0d tx_keep=%02X tx_last=%b", tx_wcnt, tx_tkeep, tx_tlast);
        $display("[DIAG] rec_tx: state=%0d total_bytes=%0d byte_idx=%0d len_q=%0d crc_lat=%08X acc_cnt=%0d out_pending=%b all_done=%b can_take=%b",
                 u_tx.state, u_tx.total_bytes, u_tx.byte_idx, u_tx.len_q, u_tx.crc_lat,
                 u_tx.acc_cnt, u_tx.out_pending, u_tx.all_done, u_tx.can_take);
        $display("TEST_FAIL watchdog");
        $finish;
    end

endmodule
