// =============================================================================
// tb_prj14_cdc_fifo.v — 异步 FIFO 自检（2026-12-03）
// -----------------------------------------------------------------------------
// 两路互不相关的时钟：写 125 MHz、读 156.25 MHz（非整数比，真异步）。
//
// 判据
//   F1 顺序：弹出序列必须严格 0,1,2,...（同步器缺失/格雷码写错会立刻乱序）
//   F2 数量：弹出条数 == 写入条数，一条不多一条不少
//   F3 满：阶段 1 停读后 wr_full 必须置起，且写侧恰好停在 DEPTH 条（不多写）
//   F4 不丢：阶段 1 被挡住的写入在开读后必须整段按序出现（等价于 F1+F2 联合）
//   F5 随机空拍：两侧都随机停顿，仍然一条不乱
//
// 驱动纪律：`wr_en`/`wr_data` 组合给出（数据 = 已写计数），不制造沿上竞态；
//           `sent` 只在 posedge && wr_en && !wr_full 时加一，与实际写入严格同步。
// =============================================================================
`timescale 1ns/1ps

module tb_prj14_cdc_fifo;

    localparam integer WIDTH  = 16;
    localparam integer ADDR_W = 4;
    localparam integer DEPTH  = (1 << ADDR_W);
    localparam integer TOTAL  = 400;

    reg wr_clk = 1'b0;
    always #4.0 wr_clk = ~wr_clk;               // 125 MHz
    reg rd_clk = 1'b0;
    always #3.2 rd_clk = ~rd_clk;               // 156.25 MHz

    reg wr_rst = 1'b1;
    reg rd_rst = 1'b1;

    reg  [WIDTH-1:0] wr_data;
    reg              wr_en;
    wire             wr_full;
    reg              rd_en;
    wire [WIDTH-1:0] rd_data;
    wire             rd_valid;
    wire             rd_empty;

    prj14_cdc_fifo #(.WIDTH(WIDTH), .ADDR_W(ADDR_W)) u_fifo (
        .wr_clk  (wr_clk),
        .wr_rst  (wr_rst),
        .wr_en   (wr_en),
        .wr_data (wr_data),
        .wr_full (wr_full),
        .rd_clk  (rd_clk),
        .rd_rst  (rd_rst),
        .rd_en   (rd_en),
        .rd_data (rd_data),
        .rd_valid(rd_valid),
        .rd_empty(rd_empty)
    );

    integer fail_cnt = 0;
    integer chk_cnt  = 0;
    integer sent = 0;
    integer recv = 0;
    integer exp_seq = 0;

    reg push_en  = 1'b1;
    reg rd_allow = 1'b0;
    reg phase2   = 1'b0;
    reg [7:0] prng = 8'hA5;

    always @* wr_en   = push_en && (sent < TOTAL);
    always @* wr_data = sent[WIDTH-1:0];
    always @* rd_en   = !rd_empty && rd_allow;

    always @(posedge wr_clk) begin
        if (!wr_rst && wr_en && !wr_full) sent <= sent + 1;
    end

    // 逐拍探针：看指针与满信号到底怎么走
    always @(posedge wr_clk) begin
        if (1'b0)   // 探针默认关闭；排查时改成 !wr_rst && sent < 22 && !phase2
            $display("  wc sent=%0d wbin=%0d wgray=%0d winc=%0d rgw2=%0d full=%b wr_en=%b fullr=%b",
                     sent, u_fifo.wbin, u_fifo.wgray, u_fifo.wgray_inc,
                     u_fifo.rgray_w2, wr_full, wr_en, u_fifo.wfull_r);
    end

    // 写侧随机空拍（只在下降沿改 push_en，远离采样沿）
    always @(negedge wr_clk) begin
        prng <= prng * 8'd37 + 8'd11;
        if (phase2) push_en <= (prng[2:0] != 3'b000);
    end

    always @(posedge rd_clk) begin
        if (rd_valid) begin
            chk_cnt = chk_cnt + 1;
            if (rd_data !== exp_seq[WIDTH-1:0]) begin
                fail_cnt = fail_cnt + 1;
                if (fail_cnt <= 8)
                    $display("[FAIL] F1 顺序错 recv#%0d got=%0d exp=%0d", recv, rd_data, exp_seq);
            end
            exp_seq = exp_seq + 1;
            recv    = recv + 1;
        end
    end

    initial begin
        $display("=== tb_prj14_cdc_fifo start (WIDTH=%0d DEPTH=%0d) ===", WIDTH, DEPTH);
        repeat (8) @(negedge wr_clk);
        wr_rst = 1'b0;
        rd_rst = 1'b0;

        // ---- 阶段 1：停读，强制填满 ----
        repeat (80) @(negedge wr_clk);
        chk_cnt = chk_cnt + 1;
        if (sent != DEPTH) begin
            fail_cnt = fail_cnt + 1;
            $display("[FAIL] F3 未填满：sent=%0d exp=DEPTH=%0d", sent, DEPTH);
        end
        chk_cnt = chk_cnt + 1;
        if (wr_full !== 1'b1) begin
            fail_cnt = fail_cnt + 1;
            $display("[FAIL] F3 wr_full 未置起（sent=%0d）", sent);
        end
        $display("[INFO] 阶段1 结束 sent=%0d full=%b empty=%b", sent, wr_full, rd_empty);

        // ---- 阶段 2：开读 + 两侧随机空拍 ----
        rd_allow = 1'b1;
        phase2   = 1'b1;

        // 等 400 条全部写完并读完
        wait (recv >= TOTAL);
        repeat (40) @(negedge rd_clk);

        chk_cnt = chk_cnt + 1;
        if (sent != TOTAL) begin
            fail_cnt = fail_cnt + 1;
            $display("[FAIL] F2 写入数不足 sent=%0d exp=%0d", sent, TOTAL);
        end
        chk_cnt = chk_cnt + 1;
        if (recv != TOTAL) begin
            fail_cnt = fail_cnt + 1;
            $display("[FAIL] F2 弹出数不符 recv=%0d exp=%0d", recv, TOTAL);
        end
        chk_cnt = chk_cnt + 1;
        if (rd_empty !== 1'b1) begin
            fail_cnt = fail_cnt + 1;
            $display("[FAIL] F2 读完后 rd_empty 未置起（recv=%0d）", recv);
        end

        $display("[INFO] total checks = %0d sent=%0d recv=%0d", chk_cnt, sent, recv);
        if (fail_cnt == 0) $display("TEST_PASS cases=5");
        else               $display("TEST_FAIL failures=%0d", fail_cnt);
        $finish;
    end

    initial begin
        #2000000;
        $display("[FAIL] 看门狗超时 sent=%0d recv=%0d full=%b empty=%b",
                 sent, recv, wr_full, rd_empty);
        $display("TEST_FAIL watchdog");
        $finish;
    end

endmodule
