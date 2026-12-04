// =============================================================================
// tb_frame_slot_ram.v — 帧槽存储自检（2026-12-03 重写）
// -----------------------------------------------------------------------------
// 旧版判据为什么是假的（已被 sim/tb_sram_probe.v 的逐沿实测证伪）：
//   旧 rd_checked 在 `@(posedge clk)` 的同一时间步（活跃区）读 rd_data，
//   此时 DUT 的非阻塞赋值尚未生效，读到的是上一拍的值 ⇒ 判据自身错位，
//   与 RTL 无关。实测 RTL 为「采样沿之后 1 拍有效、连续流满吞吐」。
//
// 本版驱动/采样纪律：**只在下降沿驱动，只在下降沿比对**
//   · 下降沿设 rd_en/rd_addr → 中间那个上升沿采样 → 下一个下降沿必已有效
//   · 驱动点距上升沿 3.2 ns，无同沿竞态
//
// 判据
//   S1 写满 8 槽后，槽 0 / 槽 7 全 256 字逐字读回，内容逐位相同（512 检）
//   S2 跨槽互不干扰：槽 1..6 抽样读回只得到本槽数据（18 检）
//   S3 读延迟恰好 1 拍：rd_en 只高一拍 → 下一拍有效；rd_en=0 期间不更新
//   S4 不写就不变：同一地址连读 3 次值恒定（3 检）
//   S5 跨槽流：一次不中断的读突发里 rd_slot 逐拍变化（12 检）
//   全程比对 rd_valid（与 rd_data 同拍寄存）：有效拍必为 1
//
// 终止标记 TEST_PASS / TEST_FAIL + 看门狗。运行：sim/run_slotram_sim.tcl
// =============================================================================
`timescale 1ns/1ps
`include "prj14_pkg.vh"

module tb_frame_slot_ram;

    localparam integer SLOT_NUM    = `P14_SLOT_NUM;
    localparam integer WORD_ADDR_W = 8;
    localparam integer SLOT_IDX_W  = `P14_SLOT_IDX_W;

    reg clk = 1'b0;
    always #3.2 clk = ~clk;                 // 156.25 MHz

    reg                    wr_en   = 1'b0;
    reg  [SLOT_IDX_W-1:0]  wr_slot = 0;
    reg  [WORD_ADDR_W-1:0] wr_addr = 0;
    reg  [63:0]            wr_data = 0;
    reg                    rd_en   = 1'b0;
    reg  [SLOT_IDX_W-1:0]  rd_slot = 0;
    reg  [WORD_ADDR_W-1:0] rd_addr = 0;
    wire [63:0]            rd_data;
    wire                   rd_valid;

    frame_slot_ram #(
        .SLOT_NUM    (SLOT_NUM),
        .WORD_ADDR_W (WORD_ADDR_W),
        .SLOT_IDX_W  (SLOT_IDX_W)
    ) dut (
        .clk_wr   (clk),
        .clk_rd   (clk),
        .wr_en    (wr_en),
        .wr_slot  (wr_slot),
        .wr_addr  (wr_addr),
        .wr_data  (wr_data),
        .rd_en    (rd_en),
        .rd_slot  (rd_slot),
        .rd_addr  (rd_addr),
        .rd_data  (rd_data),
        .rd_valid (rd_valid)
    );

    integer fail_cnt = 0;
    integer chk_cnt  = 0;
    integer s, w, k, i;

    // (slot, addr) 全 64 位唯一编码，纯拼接不用移位（避开位宽陷阱）
    function [63:0] pat(input integer sl, input integer ad);
        begin
            pat = {16'hA5C3, sl[7:0], ad[7:0], 8'h00, 8'h5A, sl[7:0], ad[7:0]};
        end
    endfunction

    task chk(input integer sl, input integer ad, input integer id);
        begin
            chk_cnt = chk_cnt + 1;
            if ((rd_data !== pat(sl, ad)) || (rd_valid !== 1'b1)) begin
                fail_cnt = fail_cnt + 1;
                if (fail_cnt <= 6)
                    $display("[FAIL] S%0d slot=%0d addr=%0d got=%016X valid=%b exp=%016X",
                             id, sl, ad, rd_data, rd_valid, pat(sl, ad));
            end
        end
    endtask

    // 全速写：1 字/拍（下降沿换地址，中间上升沿提交）
    task wr_seq(input integer sl, input integer ad0, input integer n);
        begin
            @(negedge clk);
            wr_en = 1'b1; wr_slot = sl[SLOT_IDX_W-1:0];
            for (k = 0; k < n; k = k + 1) begin
                wr_addr = ad0 + k;
                wr_data = pat(sl, ad0 + k);
                @(negedge clk);
            end
            wr_en = 1'b0;
        end
    endtask

    // 全速读：1 字/拍，在采样上升沿之后的下降沿比对
    task rd_seq(input integer sl, input integer ad0, input integer n, input integer id);
        begin
            @(negedge clk);
            rd_en = 1'b1; rd_slot = sl[SLOT_IDX_W-1:0];
            for (k = 0; k < n; k = k + 1) begin
                rd_addr = ad0 + k;
                @(negedge clk);
                chk(sl, ad0 + k, id);
            end
            rd_en = 1'b0;
        end
    endtask

    initial begin
        $display("=== tb_frame_slot_ram start ===");
        repeat (4) @(negedge clk);

        // ---- 前置：写满槽 0..7 全部 256 字 ----
        for (s = 0; s < 8; s = s + 1) wr_seq(s, 0, 256);
        repeat (2) @(negedge clk);

        // ---- S1：槽 0 / 槽 7 全槽读回 ----
        rd_seq(0, 0, 256, 1);
        rd_seq(7, 0, 256, 1);
        $display("[INFO] S1 done (2 slots x 256 words, %0d checks)", chk_cnt);

        // ---- S2：槽 1..6 抽样，互不干扰 ----
        for (s = 1; s < 7; s = s + 1) begin
            rd_seq(s, 0,   1, 2);
            rd_seq(s, 128, 1, 2);
            rd_seq(s, 255, 1, 2);
        end
        $display("[INFO] S2 done (slot isolation, %0d checks)", chk_cnt);

        // ---- S3：读延迟恰好 1 拍 + rd_en=0 期间不更新 ----
        begin : s3
            @(negedge clk);
            rd_slot = 5'd3; rd_addr = 8'd10; rd_en = 1'b1;   // 发起
            @(negedge clk);                                   // 一个上升沿已过
            rd_en = 1'b0;
            chk(3, 10, 3);                                    // 必须已有效
            // rd_en 已撤，把地址指向别处并保持 3 拍，值不得变化
            rd_addr = 8'd200;
            for (i = 0; i < 3; i = i + 1) begin
                @(negedge clk);
                chk_cnt = chk_cnt + 1;
                if ((rd_data !== pat(3, 10)) || (rd_valid !== 1'b0)) begin
                    fail_cnt = fail_cnt + 1;
                    if (fail_cnt <= 6)
                        $display("[FAIL] S3 hold got=%016X valid=%b exp=%016X valid_exp=0 (i=%0d)",
                                 rd_data, rd_valid, pat(3, 10), i);
                end
            end
            $display("[INFO] S3 done (latency=1, hold on rd_en=0)");
        end

        // ---- S4：不写就不变，同一地址连读 3 次 ----
        for (i = 0; i < 3; i = i + 1) rd_seq(4, 200, 1, 4);
        $display("[INFO] S4 done (3 repeated reads)");

        // ---- S5：一次不中断的读突发内 rd_slot 逐拍变化（槽 5:250..255 → 槽 6:0..5）----
        begin : s5
            @(negedge clk);
            rd_en = 1'b1;
            for (i = 0; i < 12; i = i + 1) begin
                if (i < 6) begin rd_slot = 5'd5; rd_addr = 8'd250 + i[7:0]; end
                else       begin rd_slot = 5'd6; rd_addr = 8'd0   + (i[7:0] - 8'd6); end
                @(negedge clk);
                if (i < 6) chk(5, 250 + i, 5);
                else       chk(6, i - 6,   5);
            end
            rd_en = 1'b0;
            $display("[INFO] S5 done (slot change mid-burst)");
        end

        repeat (4) @(negedge clk);
        $display("[INFO] total checks = %0d", chk_cnt);
        if (fail_cnt == 0) $display("TEST_PASS cases=5 checks=%0d", chk_cnt);
        else               $display("TEST_FAIL failures=%0d checks=%0d", fail_cnt, chk_cnt);
        $finish;
    end

    initial begin
        #200000;
        $display("TEST_FAIL watchdog at %0t", $time);
        $finish;
    end

endmodule
