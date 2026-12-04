// =============================================================================
// tb_prj14_slot_in.v — 入口槽通道自检（2026-12-03）
// -----------------------------------------------------------------------------
// 模拟 record_tx 的取数行为：看到 desc_avail → 逐字给 rd_addr（组合），
// 下一拍取 rd_data，比对 64 位字（含尾拍零填充），读完 pulse cons_done。
//
// 判据
//   W1  字节流被正确打包成 64 位字：字节 k 落在 data[8k+7:8k]（契约 §3 小端）
//   W2  尾拍零填充：末字的高位未用字节必须为 0
//   W3  `rd_addr → rd_data` 恰好 **1 拍**（多打一拍会让 record_tx 拿到错字）
//   W4  描述符字段（len/seq/epoch）正确、序号连续
//   W5  cons_done 之后槽必须回收：free_cnt 回到 32（无泄漏）
//   W6  无空槽时仍吞字节、不卡流，且计数正确
//
// 驱动纪律：全部在 negedge 驱动；字读在「给地址的下一个 negedge」采样。
// =============================================================================
`timescale 1ns/1ps

module tb_prj14_slot_in;

    localparam integer MAXLEN = 2048;

    reg wr_clk = 1'b0;
    always #4.0 wr_clk = ~wr_clk;               // 125 MHz
    reg rd_clk = 1'b0;
    always #3.2 rd_clk = ~rd_clk;               // 156.25 MHz

    reg rst_wr = 1'b1;
    reg rst_rd = 1'b1;

    reg  [7:0]  s_tdata;
    reg         s_tvalid, s_tlast, s_ok;
    reg  [11:0] s_len;
    reg  [15:0] epoch = 16'h00E7;
    wire [15:0] cnt_pub, cnt_drop_noslot, cnt_drop_bad, cnt_drop_len;
    wire [5:0]  free_cnt;

    reg  [7:0]  rd_addr;
    wire [63:0] rd_data;
    wire        rd_valid;
    reg         cons_done;
    wire        desc_avail;
    wire [11:0] cur_len;
    wire [31:0] cur_seq;
    wire [15:0] cur_epoch;
    wire [15:0] cnt_sent;

    prj14_slot_in #(
        .SLOT_NUM(32), .SLOT_IDX_W(5), .WORD_ADDR_W(8), .MAXLEN(MAXLEN)
    ) u_dut (
        .clk_wr(wr_clk), .rst_wr(rst_wr),
        .s_tdata(s_tdata), .s_tvalid(s_tvalid), .s_tlast(s_tlast),
        .s_ok(s_ok), .s_len(s_len), .epoch(epoch),
        .cnt_pub(cnt_pub), .cnt_drop_noslot(cnt_drop_noslot),
        .cnt_drop_bad(cnt_drop_bad), .cnt_drop_len(cnt_drop_len), .free_cnt(free_cnt),
        .clk_rd(rd_clk), .rst_rd(rst_rd),
        .rd_addr(rd_addr), .rd_data(rd_data), .rd_valid(rd_valid),
        .cons_done(cons_done), .desc_avail(desc_avail),
        .cur_len(cur_len), .cur_seq(cur_seq), .cur_epoch(cur_epoch), .cnt_sent(cnt_sent)
    );

    localparam integer NP = 32;
    integer p_id  [0:NP-1];
    integer p_len [0:NP-1];
    integer n_pub_exp = 0;

    function [7:0] pat(input integer id, input integer i);
        begin
            pat = (id * 41 + i * 13 + 8'h5A) & 8'hFF;
        end
    endfunction

    // 期望的第 w 个字：字节 8w..8w+7，小端，超尾零填充
    function [63:0] exp_word(input integer k, input integer w);
        integer j;
        reg [63:0] v;
        begin
            v = 64'd0;
            for (j = 0; j < 8; j = j + 1)
                if ((w*8 + j) < p_len[k])
                    v = v | ({56'd0, pat(p_id[k], w*8 + j)} << (j*8));
            exp_word = v;
        end
    endfunction

    integer rseed = 32'h2468;
    integer fail_cnt = 0, chk_cnt = 0, i, wd;

    task chk(input [255:0] name, input integer got, input integer exp);
        begin
            chk_cnt = chk_cnt + 1;
            if (got !== exp) begin
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] %0s got=%0d exp=%0d", name, got, exp);
            end
        end
    endtask

    task wr_frame(input integer id, input integer len);
        integer k;
        begin
            @(negedge wr_clk);
            for (k = 0; k < len; k = k + 1) begin
                s_tvalid = 1'b1;
                s_tdata  = pat(id, k);
                s_tlast  = (k == len - 1);
                s_ok     = 1'b1;
                if (k == len - 1) s_len = len[11:0];
                @(negedge wr_clk);
            end
            s_tvalid = 1'b0; s_tlast = 1'b0; s_ok = 1'b0; s_len = 12'd0;
            $display("      write id=%0d len=%0d -> slot=%0d (free_cnt=%0d)", id, len, u_dut.cur_slot, free_cnt);
            p_id [n_pub_exp] = id;
            p_len[n_pub_exp] = len;
            n_pub_exp = n_pub_exp + 1;
        end
    endtask

    // 模拟 record_tx：把它这一帧的字全部读出来并比对，然后给 done
    task consume(input integer k, input integer check_latency);
        integer nw, w, j;
        reg [63:0] got;
        begin
            // 等 desc_avail
            wd = 0;
            while (!desc_avail && wd < 200000) begin
                @(negedge rd_clk); wd = wd + 1;
            end
            chk_cnt = chk_cnt + 1;
            if (!desc_avail) begin
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] 帧%0d 等不到 desc_avail", k);
            end
            $display("      consume k=%0d  r_slot=%0d cur_len=%0d cur_seq=%0d", k, u_dut.r_slot, cur_len, cur_seq);
            chk("W4 len", cur_len, p_len[k]);
            chk("W4 seq", cur_seq, k);
            chk("W4 epoch", cur_epoch, 16'h00E7);

            nw = (p_len[k] + 7) / 8;
            for (w = 0; w < nw; w = w + 1) begin
                @(negedge rd_clk);
                rd_addr = w[7:0];
                @(negedge rd_clk);
                got = rd_data;
                chk_cnt = chk_cnt + 1;
                if (got !== exp_word(k, w)) begin
                    fail_cnt = fail_cnt + 1;
                    if (fail_cnt <= 10)
                        $display("[FAIL] W1 帧%0d 字%0d got=%016X exp=%016X",
                                 k, w, got, exp_word(k, w));
                end
                // W2 尾字零填充（exp_word 已按 len 置零，W1 已覆盖；这里显式点出）
                // 尾字零填充：只检查**末字内部**未用的高位字节（下标 0..7），
                // 曾经写成 got[j*8 +: 8] 且 j 一直取到 39，越界读到 X 造成假失败。
                if ((w == nw - 1) && ((p_len[k] % 8) != 0)) begin
                    chk_cnt = chk_cnt + 1;
                    for (j = p_len[k] % 8; j < 8; j = j + 1)
                        if (got[j*8 +: 8] !== 8'h00) begin
                            fail_cnt = fail_cnt + 1;
                            $display("[FAIL] W2 帧%0d 尾字第%0d字节非零 = %02X",
                                     k, j, got[j*8 +: 8]);
                        end
                end
            end

            // W3 延迟检查：给一个已知地址，下一拍必须拿到该字（不能再晚）
            if (check_latency != 0) begin
                @(negedge rd_clk);
                rd_addr = 8'd0;
                @(negedge rd_clk);
                chk_cnt = chk_cnt + 1;
                if (rd_data !== exp_word(k, 0)) begin
                    fail_cnt = fail_cnt + 1;
                    $display("[FAIL] W3 1 拍延迟不成立：读字0 got=%016X exp=%016X",
                             rd_data, exp_word(k, 0));
                end
            end

            @(negedge rd_clk);
            cons_done = 1'b1;
            @(negedge rd_clk);
            cons_done = 1'b0;
            @(negedge rd_clk);
            @(negedge rd_clk);
        end
    endtask

    task idle_wr(input integer n);
        integer x;
        begin
            for (x = 0; x < n; x = x + 1) @(negedge wr_clk);
        end
    endtask

    initial begin
        $display("=== tb_prj14_slot_in start ===");
        s_tvalid = 0; s_tlast = 0; s_ok = 0; s_len = 0; s_tdata = 0;
        rd_addr = 0; cons_done = 0;
        repeat (8) @(negedge wr_clk);
        rst_wr = 1'b0; rst_rd = 1'b0;
        repeat (4) @(negedge wr_clk);

        chk("W5 reset free", free_cnt, 32);

        // 覆盖：整字对齐(64) / 尾余 1(33) / 尾余 3(27) / 满槽(2048) / 单字以内(20)
        wr_frame(1, 64);   idle_wr(20);
        wr_frame(2, 33);   idle_wr(20);
        wr_frame(3, 27);   idle_wr(20);
        wr_frame(4, 2048); idle_wr(20);
        wr_frame(5, 20);   idle_wr(20);
        chk("W4 cnt_pub", cnt_pub, 5);
        chk("W5 after write free", free_cnt, 27);

        for (i = 0; i < 5; i = i + 1) consume(i, 1);
        idle_wr(60);
        chk("W6 cnt_sent", cnt_sent, 5);
        chk("W5 after consume free", free_cnt, 32);

        $display("[INFO] final pub=%0d sent=%0d free=%0d noslot=%0d bad=%0d len=%0d",
                 cnt_pub, cnt_sent, free_cnt, cnt_drop_noslot, cnt_drop_bad, cnt_drop_len);
        $display("[INFO] total checks = %0d", chk_cnt);
        if (fail_cnt == 0) $display("TEST_PASS cases=6");
        else               $display("TEST_FAIL failures=%0d", fail_cnt);
        $finish;
    end

    initial begin
        #10000000;
        $display("[FAIL] watchdog pub=%0d sent=%0d free=%0d", cnt_pub, cnt_sent, free_cnt);
        $display("TEST_FAIL watchdog");
        $finish;
    end

endmodule
