`timescale 1ns/1ps
// =============================================================================
// tb_ddr_pair.v — 用真实 IDDRE1/ODDRE1 模型判定 RGMII 半字节配对（2026-12-03）
// -----------------------------------------------------------------------------
// 唯一要回答的问题（rgmii_if 里唯一靠推理定不下来的地方）：
//   PHY 侧按 RGMII 规定「上升沿送低半字节、下降沿送高半字节」时，
//   FPGA 侧用 90° 相位时钟 + IDDRE1(SAME_EDGE_PIPELINED) 采样，
//   {Q2,Q1} 是否正好是一个字节？延迟几拍？
//
// 建模
//   clk0   125 MHz（= RGMII 转发时钟，数据在它的两个沿上变化）
//   clk90  clk0 延后 2 ns（= rgmii_if 的 clk_125，PHASE_RX=90）
//   PHY    ODDRE1(D1=byte[3:0], D2=byte[7:4]) 由 clk0 驱动  ← 规范行为
//   FPGA   IDDRE1(C=clk90, CB=~clk90, D=PHY 输出)
// 判据：把观测到的 {Q2,Q1} 序列与驱动的字节流做移位比对，某个移位下 16/16 全中
//       即 PASS，并打印该移位（这就是 RX 字节通路的固定延迟）。
// =============================================================================
module tb_ddr_pair;

    reg clk0 = 1'b0;
    always #4.0 clk0 = ~clk0;               // 125 MHz, 8 ns

    wire clk90;
    assign #2.0 clk90 = clk0;               // 90° = 2 ns

    // ---- PHY 侧：按规范在两个沿上送半字节 ----
    reg  [7:0] phy_byte = 8'h00;
    wire [3:0] ddr_line;                    // 4 根 lane，每根 1 位 DDR
    wire [3:0] q1, q2;                      // FPGA 侧解串结果

    genvar g;
    generate
        for (g = 0; g < 4; g = g + 1) begin : g_lane

            // PHY 侧：上升沿送低半字节位，下降沿送高半字节位（规范行为）
            ODDRE1 u_phy_drv (
                .D1 (phy_byte[g]),
                .D2 (phy_byte[g+4]),
                .C  (clk0),
                .SR (1'b0),
                .Q  (ddr_line[g])
            );

            // FPGA 侧：90° 时钟 + IDDRE1
            IDDRE1 #(
                .DDR_CLK_EDGE   ("SAME_EDGE_PIPELINED"),
                .IS_C_INVERTED  (1'b0),
                .IS_CB_INVERTED (1'b0)
            ) u_fpga_iddr (
                .Q1 (q1[g]),
                .Q2 (q2[g]),
                .C  (clk90),
                .CB (~clk90),
                .D  (ddr_line[g]),
                .R  (1'b0)
            );

        end
    endgenerate

    // ---- 字节流 ----
    function [7:0] bpat(input integer i);
        begin
            bpat = 8'hA0 + i[7:0];          // 0xA0,0xA1,0xA2,... 每拍唯一
        end
    endfunction

    integer cyc = 0;
    always @(posedge clk0) begin
        phy_byte <= bpat(cyc);
        cyc      <= cyc + 1;
    end

    // ---- 观测 ----
    reg [7:0] obs [0:31];
    integer   n_obs = 0;
    reg       cap   = 1'b0;

    always @(posedge clk90) begin
        if (cap && n_obs < 32) begin
            obs[n_obs] <= {q2[3:0], q1[3:0]};
            n_obs      <= n_obs + 1;
        end
    end

    integer sh, i, m, best, best_sh;

    initial begin
        $display("=== tb_ddr_pair start (expect {Q2,Q1} == 1 byte) ===");
        repeat (8) @(posedge clk0);
        cap = 1'b1;
        repeat (24) @(posedge clk0);
        cap = 1'b0;
        @(posedge clk0);

        // 移位搜索：obs[i] 应等于 bpat(i + sh)
        best = -1; best_sh = -1;
        for (sh = 0; sh <= 20; sh = sh + 1) begin
            m = 0;
            for (i = 0; i < 16; i = i + 1)
                if (obs[i+8] === bpat(i + sh)) m = m + 1;
            $display("  shift=%0d match=%0d/16", sh, m);
            if (m > best) begin best = m; best_sh = sh; end
        end

        $display("  observed[8..15] = %02X %02X %02X %02X %02X %02X %02X %02X",
                 obs[8], obs[9], obs[10], obs[11], obs[12], obs[13], obs[14], obs[15]);
        $display("  bpat[0..7]     = %02X %02X %02X %02X %02X %02X %02X %02X",
                 bpat(0), bpat(1), bpat(2), bpat(3), bpat(4), bpat(5), bpat(6), bpat(7));

        if (best == 16) begin
            $display("PAIR_PASS best_shift=%0d (latency_cycles)", best_sh);
        end else begin
            $display("PAIR_FAIL best_match=%0d/16 at shift=%0d", best, best_sh);
        end
        $finish;
    end

    initial begin
        #20000;
        $display("PAIR_FAIL watchdog");
        $finish;
    end

endmodule
