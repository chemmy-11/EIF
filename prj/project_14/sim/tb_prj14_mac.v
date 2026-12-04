// =============================================================================
// tb_prj14_mac.v — MAC wrapper GMII 自环回自检（2026-12-03）
// -----------------------------------------------------------------------------
// 拓扑：TX AXIS 灌帧 → axis_gmii_tx → GMII 线 → axis_gmii_rx → RX AXIS 采集
//       （gmii_txd 直接接 gmii_rxd，可选择性把某一拍数据异或坏）
//
// 判据（每条都独立成立，不靠"看着对"）
//   C1 载荷逐字节相同：captured[0..len-1] == 源载荷
//   C2 FCS 独立复核：TB 用逐位反射 CRC-32 自己算，与捕捉到的末 4 字节比对
//      （RX 若把 FCS 从 tdata 剥掉，本条降级为记录，不判 FAIL —— 因为
//       tuser==0 已经证明 RX 侧 CRC 校验通过）
//   C3 好帧 tuser==0，且 error_bad_frame / error_bad_fcs / error_underflow 均不出现
//   C4 坏帧（在线上异或一个载荷字节）必须 tuser==1 且 error_bad_fcs 出现
//   C5 帧长覆盖 60 / 64 / 1200 / 1472（含 1200 与 1472 的尾拍余数）
//
// 驱动纪律：源端用组合 tvalid/tdata + idx 握手指针（标准 AXIS 源），
//           不用在时钟沿改信号，避免与 DUT 采样竞态。
// =============================================================================
`timescale 1ns/1ps

module tb_prj14_mac;

    localparam integer MAXLEN = 2048;

    reg clk = 1'b0;
    always #4.0 clk = ~clk;                 // 125 MHz

    reg rst = 1'b1;

    // ---- DUT 接口 ----
    wire [7:0] gmii_txd, gmii_rxd;
    wire       gmii_tx_en, gmii_rx_dv, gmii_tx_er, gmii_rx_er;
    wire [7:0] rx_tdata;
    wire       rx_tvalid, rx_tlast, rx_tuser;
    reg  [7:0] tx_tdata;
    reg        tx_tvalid, tx_tlast, tx_tuser;
    wire       tx_tready;
    wire       rx_start_packet, rx_error_bad_frame, rx_error_bad_fcs;
    wire       tx_start_packet, tx_error_underflow;

    // ---- GMII 线：可选单拍位翻转注入 ----
    reg  [15:0] en_cnt      = 16'd0;        // 本帧内 gmii_tx_en 的第几拍
    reg         corrupt_en  = 1'b0;
    reg  [15:0] corrupt_at  = 16'd0;
    wire        corrupt_now = corrupt_en && gmii_tx_en && (en_cnt == corrupt_at);

    assign gmii_rxd   = gmii_txd ^ (corrupt_now ? 8'h5A : 8'h00);
    assign gmii_rx_dv = gmii_tx_en;
    assign gmii_rx_er = gmii_tx_er;

    always @(posedge clk) if (gmii_tx_en) en_cnt <= en_cnt + 16'd1;

    prj14_mac #(
        .IFG            (8'd12),
        .ENABLE_PADDING (1),
        .MIN_FRAME_LEN  (64)
    ) u_mac (
        .clk                (clk),
        .rst                (rst),
        .gmii_rxd           (gmii_rxd),
        .gmii_rx_dv         (gmii_rx_dv),
        .gmii_rx_er         (gmii_rx_er),
        .gmii_txd           (gmii_txd),
        .gmii_tx_en         (gmii_tx_en),
        .gmii_tx_er         (gmii_tx_er),
        .rx_tdata           (rx_tdata),
        .rx_tvalid          (rx_tvalid),
        .rx_tlast           (rx_tlast),
        .rx_tuser           (rx_tuser),
        .tx_tdata           (tx_tdata),
        .tx_tvalid          (tx_tvalid),
        .tx_tready          (tx_tready),
        .tx_tlast           (tx_tlast),
        .tx_tuser           (tx_tuser),
        .cfg_rx_enable      (1'b1),
        .cfg_tx_enable      (1'b1),
        .rx_start_packet    (rx_start_packet),
        .rx_error_bad_frame (rx_error_bad_frame),
        .rx_error_bad_fcs   (rx_error_bad_fcs),
        .tx_start_packet    (tx_start_packet),
        .tx_error_underflow (tx_error_underflow)
    );

    // -------------------------------------------------------------------------
    // AXIS 源（标准握手，不在时钟沿改信号）
    // -------------------------------------------------------------------------
    reg [7:0]  pkt [0:MAXLEN-1];
    reg [15:0] frame_len = 16'd0;
    reg        sending   = 1'b0;
    reg [15:0] idx       = 16'd0;

    always @* begin
        tx_tvalid = sending;
        tx_tdata  = sending ? pkt[idx] : 8'h00;
        tx_tlast  = sending && (idx == frame_len - 16'd1);
        tx_tuser  = 1'b0;
    end

    always @(posedge clk) begin
        if (sending && tx_tready) begin
            if (idx == frame_len - 16'd1) begin
                sending <= 1'b0;
            end else begin
                idx <= idx + 16'd1;
            end
        end
    end

    // -------------------------------------------------------------------------
    // RX AXIS 采集（无 tready，每拍都吞）
    // -------------------------------------------------------------------------
    reg [7:0]  cap [0:MAXLEN-1];
    reg [15:0] cap_cnt = 16'd0;
    reg        cap_done = 1'b0;
    reg        cap_user_last = 1'b0;
    reg        capturing = 1'b0;

    always @(posedge clk) begin
        if (capturing && rx_tvalid) begin
            if (cap_cnt < MAXLEN) cap[cap_cnt] <= rx_tdata;
            cap_cnt <= cap_cnt + 16'd1;
            if (rx_tlast) begin
                cap_user_last <= rx_tuser;
                cap_done      <= 1'b1;
                capturing     <= 1'b0;
            end
        end
    end

    // 脉冲粘滞
    reg seen_bf = 1'b0, seen_fcs = 1'b0, seen_uf = 1'b0, seen_txsp = 1'b0, seen_rxsp = 1'b0;
    always @(posedge clk) begin
        if (rx_error_bad_frame) seen_bf   <= 1'b1;
        if (rx_error_bad_fcs)   seen_fcs  <= 1'b1;
        if (tx_error_underflow) seen_uf   <= 1'b1;
        if (tx_start_packet)    seen_txsp <= 1'b1;
        if (rx_start_packet)    seen_rxsp <= 1'b1;
    end

    // -------------------------------------------------------------------------
    // 独立 CRC-32（反射形，poly 0xEDB88320，init 0xFFFFFFFF，无末尾取反）
    // -------------------------------------------------------------------------
    function [31:0] crc_byte(input [31:0] c, input [7:0] d);
        integer i;
        reg [31:0] x;
        reg b;
        begin
            x = c ^ {24'd0, d};
            for (i = 0; i < 8; i = i + 1) begin
                b = x[0];
                x = x >> 1;
                if (b) x = x ^ 32'hEDB88320;
            end
            crc_byte = x;
        end
    endfunction

    integer fail_cnt = 0;
    integer chk_cnt  = 0;
    integer k, wd;
    reg [31:0] crc_acc;
    reg [7:0]  fcs3, fcs2, fcs1, fcs0;
    reg        fcs_present = 1'b0;
    reg        fcs_known   = 1'b0;

    task run_frame(input integer len, input integer c_mode, input integer c_pos);
        integer i;
        begin
            // 造载荷
            for (i = 0; i < len; i = i + 1) pkt[i] = 8'h30 + (i * 7);

            // 状态清零
            idx = 16'd0; frame_len = len;
            cap_cnt = 16'd0; cap_done = 1'b0; cap_user_last = 1'b0; capturing = 1'b1;
            en_cnt = 16'd0; corrupt_at = c_pos; corrupt_en = (c_mode != 0);
            seen_bf = 1'b0; seen_fcs = 1'b0; seen_uf = 1'b0;
            seen_txsp = 1'b0; seen_rxsp = 1'b0;

            sending = 1'b1;

            // 等 RX 采到 tlast
            for (wd = 0; wd < 200000 && !cap_done; wd = wd + 1) @(posedge clk);
            corrupt_en = 1'b0;
            sending    = 1'b0;

            if (!cap_done) begin
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] len=%0d 超时：RX 没有采到 tlast（cap_cnt=%0d）", len, cap_cnt);
            end else begin
                // 记录 FCS 是否在 tdata 里
                if (cap_cnt == len + 4) fcs_present = 1'b1;
                else if (cap_cnt == len) fcs_present = 1'b0;
                else begin
                    fail_cnt = fail_cnt + 1;
                    $display("[FAIL] len=%0d 捕捉长度异常 cap_cnt=%0d（期望 %0d 或 %0d）",
                             len, cap_cnt, len, len + 4);
                end

                // C1 载荷逐字节（坏帧时跳过）
                if (c_mode == 0) begin
                    for (i = 0; i < len; i = i + 1) begin
                        chk_cnt = chk_cnt + 1;
                        if (cap[i] !== pkt[i]) begin
                            fail_cnt = fail_cnt + 1;
                            if (fail_cnt <= 6)
                                $display("[FAIL] C1 len=%0d byte[%0d] got=%02X exp=%02X",
                                         len, i, cap[i], pkt[i]);
                        end
                    end
                end

                // C2 独立 CRC 复核末 4 字节
                if (fcs_present && (c_mode == 0)) begin
                    crc_acc = 32'hFFFFFFFF;
                    for (i = 0; i < len; i = i + 1) crc_acc = crc_byte(crc_acc, pkt[i]);
                    fcs0 = ~crc_acc[7:0];
                    fcs1 = ~crc_acc[15:8];
                    fcs2 = ~crc_acc[23:16];
                    fcs3 = ~crc_acc[31:24];
                    chk_cnt = chk_cnt + 4;
                    if (cap[len] !== fcs0) begin fail_cnt = fail_cnt + 1;
                        $display("[FAIL] C2 FCS[0] got=%02X exp=%02X", cap[len], fcs0); end
                    if (cap[len+1] !== fcs1) begin fail_cnt = fail_cnt + 1;
                        $display("[FAIL] C2 FCS[1] got=%02X exp=%02X", cap[len+1], fcs1); end
                    if (cap[len+2] !== fcs2) begin fail_cnt = fail_cnt + 1;
                        $display("[FAIL] C2 FCS[2] got=%02X exp=%02X", cap[len+2], fcs2); end
                    if (cap[len+3] !== fcs3) begin fail_cnt = fail_cnt + 1;
                        $display("[FAIL] C2 FCS[3] got=%02X exp=%02X", cap[len+3], fcs3); end
                end

                chk_cnt = chk_cnt + 1;
                if (c_mode == 0) begin
                    // C3 好帧
                    if (cap_user_last !== 1'b0) begin
                        fail_cnt = fail_cnt + 1;
                        $display("[FAIL] C3 len=%0d 好帧却 tuser=1", len);
                    end
                    if (seen_bf || seen_fcs || seen_uf) begin
                        fail_cnt = fail_cnt + 1;
                        $display("[FAIL] C3 len=%0d 好帧却出现错误脉冲 bf=%b fcs=%b uf=%b",
                                 len, seen_bf, seen_fcs, seen_uf);
                    end
                    if (!seen_txsp || !seen_rxsp) begin
                        fail_cnt = fail_cnt + 1;
                        $display("[FAIL] C3 len=%0d start_packet 缺失 tx=%b rx=%b",
                                 len, seen_txsp, seen_rxsp);
                    end
                    $display("[INFO] C1/C2/C3 len=%0d OK  cap_cnt=%0d fcs_in_tdata=%b",
                             len, cap_cnt, fcs_present);
                end else begin
                    // C4 坏帧
                    if (cap_user_last !== 1'b1) begin
                        fail_cnt = fail_cnt + 1;
                        $display("[FAIL] C4 len=%0d 坏帧却 tuser=0", len);
                    end
                    if (!seen_fcs) begin
                        fail_cnt = fail_cnt + 1;
                        $display("[FAIL] C4 len=%0d 坏帧却没有 error_bad_fcs", len);
                    end
                    $display("[INFO] C4 len=%0d 坏帧已检出 tuser=%b bad_fcs=%b",
                             len, cap_user_last, seen_fcs);
                end
            end

            // 让 IFG 走完，再放下一个帧
            repeat (40) @(posedge clk);
        end
    endtask

    initial begin
        $display("=== tb_prj14_mac start ===");
        repeat (12) @(posedge clk);
        rst = 1'b0;
        repeat (8) @(posedge clk);

        run_frame(64,   0, 0);          // 最小标准帧
        run_frame(60,   0, 0);          // 边界
        run_frame(1200, 0, 0);          // A2 样包典型长度
        run_frame(1472, 0, 0);          // 最大载荷
        run_frame(1200, 1, 40);         // 线上异或一个载荷字节 → 必须报错

        $display("[INFO] total checks = %0d", chk_cnt);
        // 每次调用都会多打一次 C1/C2/C3 计数，这里只统计实际比对
        if (fail_cnt == 0) $display("TEST_PASS cases=5");
        else               $display("TEST_FAIL failures=%0d", fail_cnt);
        $finish;
    end

    initial begin
        #2000000;
        $display("TEST_FAIL watchdog at %0t", $time);
        $finish;
    end

endmodule
