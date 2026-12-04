// =============================================================================
// tb_prj14_slot_pool.v — 槽池自检（2026-12-03，第二版）
// -----------------------------------------------------------------------------
// 两路真异步时钟：写 125 MHz、读 156.25 MHz。
//
// 第一版为什么错：它把「写入索引」当成「发布索引」——阶段 C 写了 3 帧但只有 1 帧
// 发布，于是从阶段 D 起期望值整体错位（实测 r_len 呈 20..27 的错位循环、
// 每帧字节全错）。本版按「实际发布」建立期望表 p_id[]/p_len[]，读侧直接按
// 发布索引 k 比对，并期望 e_seq == k（序号只在发布时 +1，被丢弃的帧不占序号）。
//
// 阶段
//   A 写 8 帧正常帧（20/28/33/64/100/777/1200/2048，覆盖全部尾拍余数档）
//   B 读 8 帧逐字节比对（e_ready 随机空拍）
//   C 写 3 帧：坏帧(ok=0)、长度不符、1 帧正常 → 只有 1 帧发布
//   D 读第 9 帧（发布索引 8）
//   E 连写 32 帧不读 → free_cnt 归零；再写 1 帧必须判无槽
//   F 读完这 32 帧 → free_cnt 必须回到 32
//
// 判据 C1..C6 见 goal 里那份计划；关键的可证伪点是 C5（无槽泄漏）。
// 驱动纪律：所有驱动只在 negedge；采样也在 negedge（DUT 输出在两沿之间稳定）。
// 随机化用**变量**种子：`$random(11)` 用常量种子会每次返回同一个数。
// =============================================================================
`timescale 1ns/1ps

module tb_prj14_slot_pool;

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
    reg  [15:0] epoch = 16'h1234;
    wire [15:0] cnt_pub, cnt_drop_noslot, cnt_drop_bad, cnt_drop_len;
    wire [5:0]  free_cnt;

    wire        e_tvalid;
    wire [7:0]  e_tdata;
    wire        e_tlast;
    reg         e_ready;
    wire [11:0] e_len;
    wire [31:0] e_seq;
    wire [15:0] e_epoch;
    wire [15:0] cnt_sent;

    prj14_slot_pool #(
        .SLOT_NUM(32), .SLOT_IDX_W(5), .WORD_ADDR_W(8), .MAXLEN(MAXLEN)
    ) u_dut (
        .clk_wr (wr_clk), .rst_wr (rst_wr),
        .s_tdata(s_tdata), .s_tvalid(s_tvalid), .s_tlast(s_tlast),
        .s_ok(s_ok), .s_len(s_len), .epoch(epoch),
        .cnt_pub(cnt_pub), .cnt_drop_noslot(cnt_drop_noslot),
        .cnt_drop_bad(cnt_drop_bad), .cnt_drop_len(cnt_drop_len), .free_cnt(free_cnt),
        .clk_rd (rd_clk), .rst_rd (rst_rd),
        .e_tvalid(e_tvalid), .e_tdata(e_tdata), .e_tlast(e_tlast), .e_ready(e_ready),
        .e_len(e_len), .e_seq(e_seq), .e_epoch(e_epoch), .cnt_sent(cnt_sent)
    );

    // -------------------------------------------------------------------------
    // 期望表（只记已发布的帧）
    // -------------------------------------------------------------------------
    localparam integer NP = 128;
    integer p_id  [0:NP-1];
    integer p_len [0:NP-1];
    integer n_pub_exp = 0;
    integer n_read    = 0;

    function [7:0] pat(input integer id, input integer i);
        begin
            pat = (id * 37 + i * 13 + 8'h5A) & 8'hFF;
        end
    endfunction

    integer rseed = 32'h1234;
    integer fail_cnt = 0;
    integer chk_cnt  = 0;
    integer i, wd;

    // -------------------------------------------------------------------------
    // 写一帧；自行判定它是否会发布，并登记期望表
    // -------------------------------------------------------------------------
    task wr_frame(input integer id, input integer len, input integer bad,
                  input integer len_override);
        integer k;
        begin
            @(negedge wr_clk);
            for (k = 0; k < len; k = k + 1) begin
                s_tvalid = 1'b1;
                s_tdata  = pat(id, k);
                s_tlast  = (k == len - 1);
                s_ok     = (bad == 0);
                if (k == len - 1)
                    s_len = (len_override >= 0) ? len_override[11:0] : len[11:0];
                @(negedge wr_clk);
            end
            s_tvalid = 1'b0;
            s_tlast  = 1'b0;
            s_ok     = 1'b0;
            s_len    = 12'd0;
            // 与 RTL 判定一致：ok && 长度自洽 && 20<=len<=2048 才发布
            if ((bad == 0) && (len_override < 0) && (len >= 20) && (len <= MAXLEN)) begin
                p_id [n_pub_exp] = id;
                p_len[n_pub_exp] = len;
                n_pub_exp = n_pub_exp + 1;
            end
        end
    endtask

    // -------------------------------------------------------------------------
    // 读第 k 个发布帧并逐字节比对
    // -------------------------------------------------------------------------
    task rd_frame(input integer k, input integer random_ready);
        integer idx, got_last, f_byte_err, f_last_err, f_seq_err, f_len_err;
        begin
            idx = 0; wd = 0; got_last = 0;
            f_byte_err = 0; f_last_err = 0; f_seq_err = 0; f_len_err = 0;
            while (wd < 400000) begin
                @(negedge rd_clk);
                e_ready = (random_ready == 0) ? 1'b1 : (($random(rseed) & 3) != 0);
                if (e_ready && e_tvalid) begin
                    chk_cnt = chk_cnt + 1;
                    if (e_tdata !== pat(p_id[k], idx)) begin
                        fail_cnt = fail_cnt + 1;
                        f_byte_err = f_byte_err + 1;
                        if (f_byte_err == 1)
                            $display("      first byte err f%0d idx%0d got=%02X exp=%02X",
                                     k, idx, e_tdata, pat(p_id[k], idx));
                    end
                    chk_cnt = chk_cnt + 1;
                    if (e_len !== p_len[k][11:0]) f_len_err = f_len_err + 1;
                    chk_cnt = chk_cnt + 1;
                    if (e_seq !== k[31:0])        f_seq_err = f_seq_err + 1;
                    chk_cnt = chk_cnt + 1;
                    if (e_epoch !== 16'h1234) begin
                        fail_cnt = fail_cnt + 1;
                        $display("[FAIL] C2 f%0d e_epoch=%04X", k, e_epoch);
                    end
                    if (e_tlast) begin
                        chk_cnt = chk_cnt + 1;
                        if (idx != p_len[k] - 1) f_last_err = 1;
                        got_last = 1;
                        wd = 400000;
                    end else idx = idx + 1;
                end
                wd = wd + 1;
            end
            @(negedge rd_clk);
            e_ready = 1'b0;

            fail_cnt = fail_cnt + f_byte_err + f_seq_err + f_len_err;
            chk_cnt  = chk_cnt + 1;
            if (!got_last) begin
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] f%0d timeout: got %0d bytes, exp %0d", k, idx, p_len[k]);
            end
            if (f_last_err) fail_cnt = fail_cnt + 1;
            $display("[SUM] f%0d id=%0d len=%0d ngot=%0d byte_err=%0d len_err=%0d seq_err=%0d tlast_err=%0d",
                     k, p_id[k], p_len[k], idx, f_byte_err, f_len_err, f_seq_err, f_last_err);
            n_read = n_read + 1;
        end
    endtask

    task idle_wr(input integer n);
        integer k;
        begin
            for (k = 0; k < n; k = k + 1) @(negedge wr_clk);
        end
    endtask

    // -------------------------------------------------------------------------
    initial begin
        $display("=== tb_prj14_slot_pool start ===");
        s_tvalid = 0; s_tlast = 0; s_ok = 0; s_len = 0; s_tdata = 0; e_ready = 0;
        repeat (8) @(negedge wr_clk);
        rst_wr = 1'b0;
        rst_rd = 1'b0;
        repeat (4) @(negedge wr_clk);

        chk_cnt = chk_cnt + 1;
        if (free_cnt !== 6'd32) begin
            fail_cnt = fail_cnt + 1;
            $display("[FAIL] C5 reset free_cnt=%0d exp=32", free_cnt);
        end

        // ---- A：8 帧正常帧 ----
        wr_frame(1, 20,   0, -1);
        wr_frame(2, 28,   0, -1);
        wr_frame(3, 33,   0, -1);
        wr_frame(4, 64,   0, -1);
        wr_frame(5, 100,  0, -1);
        wr_frame(6, 777,  0, -1);
        wr_frame(7, 1200, 0, -1);
        wr_frame(8, 2048, 0, -1);
        idle_wr(40);
        chk_cnt = chk_cnt + 1;
        if (cnt_pub !== 16'd8) begin
            fail_cnt = fail_cnt + 1;
            $display("[FAIL] C3 cnt_pub=%0d exp=8", cnt_pub);
        end
        chk_cnt = chk_cnt + 1;
        if (free_cnt !== 6'd24) begin
            fail_cnt = fail_cnt + 1;
            $display("[FAIL] C5 afterA free=%0d exp=24", free_cnt);
        end
        $display("[INFO] A done pub=%0d free=%0d", cnt_pub, free_cnt);

        // ---- B：读 8 帧 ----
        for (i = 0; i < 8; i = i + 1) rd_frame(i, 1);
        idle_wr(60);
        chk_cnt = chk_cnt + 1;
        if (free_cnt !== 6'd32) begin
            fail_cnt = fail_cnt + 1;
            $display("[FAIL] C5 afterB free=%0d exp=32 (slot leak)", free_cnt);
        end
        $display("[INFO] B done sent=%0d free=%0d", cnt_sent, free_cnt);

        // ---- C：异常帧 ----
        wr_frame(9,  100, 1, -1);      // 坏帧 → 丢弃
        wr_frame(10, 100, 0, 50);      // 长度不符 → 丢弃
        wr_frame(11, 100, 0, -1);      // 正常 → 发布（发布索引 8）
        idle_wr(40);
        chk_cnt = chk_cnt + 1;
        if (cnt_drop_bad !== 16'd1) begin
            fail_cnt = fail_cnt + 1;
            $display("[FAIL] C4 bad=%0d exp=1", cnt_drop_bad);
        end
        chk_cnt = chk_cnt + 1;
        if (cnt_drop_len !== 16'd1) begin
            fail_cnt = fail_cnt + 1;
            $display("[FAIL] C4 len=%0d exp=1", cnt_drop_len);
        end
        chk_cnt = chk_cnt + 1;
        if (cnt_pub !== 16'd9) begin
            fail_cnt = fail_cnt + 1;
            $display("[FAIL] C3 cnt_pub=%0d exp=9", cnt_pub);
        end
        $display("[INFO] C done bad=%0d len=%0d noslot=%0d pub=%0d free=%0d",
                 cnt_drop_bad, cnt_drop_len, cnt_drop_noslot, cnt_pub, free_cnt);

        // ---- D：读第 9 帧 ----
        rd_frame(8, 1);
        idle_wr(40);
        chk_cnt = chk_cnt + 1;
        if (free_cnt !== 6'd32) begin
            fail_cnt = fail_cnt + 1;
            $display("[FAIL] C5 afterD free=%0d exp=32", free_cnt);
        end

        // ---- E：填满 32 槽 + 第 33 帧判无槽 ----
        for (i = 0; i < 32; i = i + 1) wr_frame(100+i, 20 + (i % 8), 0, -1);
        idle_wr(40);
        chk_cnt = chk_cnt + 1;
        if (free_cnt !== 6'd0) begin
            fail_cnt = fail_cnt + 1;
            $display("[FAIL] C5 full free=%0d exp=0", free_cnt);
        end
        wr_frame(200, 64, 0, -1);           // 无槽
        idle_wr(40);
        chk_cnt = chk_cnt + 1;
        if (cnt_drop_noslot !== 16'd1) begin
            fail_cnt = fail_cnt + 1;
            $display("[FAIL] C4 noslot=%0d exp=1", cnt_drop_noslot);
        end
        chk_cnt = chk_cnt + 1;
        if (cnt_pub !== 16'd41) begin
            fail_cnt = fail_cnt + 1;
            $display("[FAIL] C3 cnt_pub=%0d exp=41", cnt_pub);
        end
        $display("[INFO] E done free=%0d noslot=%0d pub=%0d", free_cnt, cnt_drop_noslot, cnt_pub);

        // ---- F：读完 32 帧 ----
        for (i = 9; i < 41; i = i + 1) rd_frame(i, 1);
        idle_wr(80);
        chk_cnt = chk_cnt + 1;
        if (free_cnt !== 6'd32) begin
            fail_cnt = fail_cnt + 1;
            $display("[FAIL] C5 final free=%0d exp=32 (slot leak)", free_cnt);
        end
        chk_cnt = chk_cnt + 1;
        if (cnt_sent !== 16'd41) begin
            fail_cnt = fail_cnt + 1;
            $display("[FAIL] C3 cnt_sent=%0d exp=41", cnt_sent);
        end

        $display("[INFO] final pub=%0d sent=%0d bad=%0d len=%0d noslot=%0d free=%0d",
                 cnt_pub, cnt_sent, cnt_drop_bad, cnt_drop_len, cnt_drop_noslot, free_cnt);
        $display("[INFO] total checks = %0d", chk_cnt);
        if (fail_cnt == 0) $display("TEST_PASS cases=6");
        else               $display("TEST_FAIL failures=%0d", fail_cnt);
        $finish;
    end

    initial begin
        #40000000;
        $display("[FAIL] watchdog sent=%0d pub=%0d free=%0d", cnt_sent, cnt_pub, free_cnt);
        $display("TEST_FAIL watchdog");
        $finish;
    end

endmodule
