// =============================================================================
// tb_relay17.v -- prj17 数据面定向测试（R2 DDR 帧队列 / R3 端口路由与容量 / R4 门控）
// -----------------------------------------------------------------------------
// 判据来源：任务书 §4 R2/R3/R4 的离线部分。
// 每个用例打印 PASS/FAIL，末尾汇总 ERROR 计数并以 $finish 退出。
// 时钟：clk_a/b/c=156.25 MHz，ui_clk=300 MHz，clk_100m=100 MHz，clk_mac=125 MHz。
// =============================================================================
`timescale 1ns / 1ps

module tb_relay17;

    // ---------------- 时钟 ----------------
    reg clk_a = 0, clk_b = 0, clk_c = 0, clk_mac = 0, ui_clk = 0, clk_100m = 0;
    always #3.2 clk_a = ~clk_a;
    always #3.2 clk_b = ~clk_b;
    always #3.2 clk_c = ~clk_c;
    always #4.0 clk_mac = ~clk_mac;
    always #1.6667 ui_clk = ~ui_clk;
    always #5.0 clk_100m = ~clk_100m;

    reg rst_n = 0;

    // ---------------- DUT 接口 ----------------
    reg  [63:0] a_rx_tdata = 0;
    reg  [7:0]  a_rx_tkeep = 0;
    reg         a_rx_tlast = 0;
    reg         a_rx_tvalid = 0;
    wire [63:0] b_tx_tdata;
    wire [7:0]  b_tx_tkeep;
    wire        b_tx_tlast, b_tx_tvalid;
    reg         b_tx_tready = 1;

    reg  [63:0] b_rx_tdata = 0;
    reg  [7:0]  b_rx_tkeep = 0;
    reg         b_rx_tlast = 0;
    reg         b_rx_tvalid = 0;
    wire [63:0] a_tx_tdata;
    wire [7:0]  a_tx_tkeep;
    wire        a_tx_tlast, a_tx_tvalid;
    reg         a_tx_tready = 1;

    reg  [63:0] c_rx_tdata = 0;
    reg  [7:0]  c_rx_tkeep = 0;
    reg         c_rx_tlast = 0;
    reg         c_rx_tvalid = 0;
    wire [63:0] c_tx_tdata;
    wire [7:0]  c_tx_tkeep;
    wire        c_tx_tlast, c_tx_tvalid;
    reg         c_tx_tready = 1;

    reg  [7:0]  gmii_rxd = 0;
    reg         gmii_rx_dv = 0, gmii_rx_er = 0;
    wire [7:0]  gmii_txd;
    wire        gmii_tx_en, gmii_tx_er;

    reg  [15:0] cfg_run_id = 16'h1234;
    reg  [15:0] cfg_txn_id = 16'h0004;
    reg  [31:0] cfg_open_ms = 32'd10;
    reg  [31:0] cfg_budget = 32'd1000;
    reg  [31:0] cfg_guard = 32'd100;
    reg         p_open = 0, p_close = 0, p_reset = 0, p_clear = 0;
    reg         inject_err = 0;

    wire        gate_active;
    wire [31:0] remain_ticks, applied_tick;
    wire        applied_valid;
    wire [15:0] free_slots, peak_used;
    wire [31:0] wr_frames, rd_frames, wr_drops, bresp_err;
    wire [31:0] ddr_wr_beats, ddr_rd_beats;
    wire [31:0] ack_frames, outlet_frames;

    relay17_sim_top dut (
        .clk_a(clk_a), .clk_b(clk_b), .clk_c(clk_c), .clk_mac(clk_mac),
        .ui_clk(ui_clk), .clk_100m(clk_100m), .rst_n(rst_n),
        .a_rx_tdata(a_rx_tdata), .a_rx_tkeep(a_rx_tkeep), .a_rx_tlast(a_rx_tlast),
        .a_rx_tvalid(a_rx_tvalid),
        .b_tx_tdata(b_tx_tdata), .b_tx_tkeep(b_tx_tkeep), .b_tx_tlast(b_tx_tlast),
        .b_tx_tvalid(b_tx_tvalid), .b_tx_tready(b_tx_tready),
        .b_rx_tdata(b_rx_tdata), .b_rx_tkeep(b_rx_tkeep), .b_rx_tlast(b_rx_tlast),
        .b_rx_tvalid(b_rx_tvalid),
        .a_tx_tdata(a_tx_tdata), .a_tx_tkeep(a_tx_tkeep), .a_tx_tlast(a_tx_tlast),
        .a_tx_tvalid(a_tx_tvalid), .a_tx_tready(a_tx_tready),
        .c_rx_tdata(c_rx_tdata), .c_rx_tkeep(c_rx_tkeep), .c_rx_tlast(c_rx_tlast),
        .c_rx_tvalid(c_rx_tvalid),
        .c_tx_tdata(c_tx_tdata), .c_tx_tkeep(c_tx_tkeep), .c_tx_tlast(c_tx_tlast),
        .c_tx_tvalid(c_tx_tvalid), .c_tx_tready(c_tx_tready),
        .gmii_rxd(gmii_rxd), .gmii_rx_dv(gmii_rx_dv), .gmii_rx_er(gmii_rx_er),
        .gmii_txd(gmii_txd), .gmii_tx_en(gmii_tx_en), .gmii_tx_er(gmii_tx_er),
        .cfg_run_id(cfg_run_id), .cfg_txn_id(cfg_txn_id),
        .cfg_open_ms(cfg_open_ms), .cfg_budget_ticks(cfg_budget),
        .cfg_guard_ticks(cfg_guard),
        .p_open(p_open), .p_close(p_close), .p_reset(p_reset), .p_clear(p_clear),
        .inject_bresp_err(inject_err),
        .gate_active(gate_active), .remain_ticks(remain_ticks),
        .applied_tick(applied_tick), .applied_valid(applied_valid),
        .free_slots(free_slots), .peak_used(peak_used),
        .wr_frames(wr_frames), .rd_frames(rd_frames), .wr_drops(wr_drops),
        .bresp_err(bresp_err), .ddr_wr_beats(ddr_wr_beats), .ddr_rd_beats(ddr_rd_beats),
        .ack_frames(ack_frames), .outlet_frames(outlet_frames)
    );

    // ---------------- 统计与工具 ----------------
    integer errors = 0;
    integer tests  = 0;

    task check;
        input [255:0] name;
        input integer cond;
        begin
            tests = tests + 1;
            if (cond) $display("PASS  %0s", name);
            else begin
                $display("FAIL  %0s", name);
                errors = errors + 1;
            end
        end
    endtask

    // SFPB TX 接收缓冲
    reg [7:0] b_rxbuf [0:4095];
    integer   b_rxlen = 0;
    integer   b_lastlen = 0;
    integer   b_rxframes = 0;
    reg       b_mon_en = 1;
    reg       b_dbg_first = 0;
    integer   lane_i;

    always @(posedge clk_b) begin
        if (b_mon_en && b_tx_tvalid && b_tx_tready) begin
            if (!b_dbg_first) begin
                b_dbg_first = 1;
                $display("DBG_TX first beat td=%016h keep=%02h last=%b", b_tx_tdata, b_tx_tkeep, b_tx_tlast);
            end
            for (lane_i = 0; lane_i < 8; lane_i = lane_i + 1) begin
                if (b_tx_tkeep[lane_i]) begin
                    b_rxbuf[b_rxlen] = b_tx_tdata[lane_i*8 +: 8];
                    b_rxlen = b_rxlen + 1;
                end
            end
            if (b_tx_tlast) begin
                b_lastlen  = b_rxlen;
                b_rxframes = b_rxframes + 1;
                b_rxlen    = 0;
            end
        end
    end

    integer c_txframes = 0;
    always @(posedge clk_c)
        if (c_tx_tvalid && c_tx_tready && c_tx_tlast) c_txframes = c_txframes + 1;

    // T9 用：逐帧逐字节核对（59 帧 x 200 B，第 k 帧第 j 字节 = (k*7 + j) & 0xFF）
    reg     t9_arm = 0;
    integer t9_frames = 0;
    integer t9_mismatch = 0;
    integer t9_bytes = 0;
    integer t9_lane;

    always @(posedge clk_b) begin
        if (t9_arm && b_tx_tvalid && b_tx_tready) begin
            for (t9_lane = 0; t9_lane < 8; t9_lane = t9_lane + 1) begin
                if (b_tx_tkeep[t9_lane]) begin
                    if (b_tx_tdata[t9_lane*8 +: 8] !== (((t9_frames * 7) + t9_bytes) & 8'hFF))
                        t9_mismatch = t9_mismatch + 1;
                    t9_bytes = t9_bytes + 1;
                end
            end
            if (b_tx_tlast) begin
                t9_frames = t9_frames + 1;
                t9_bytes  = 0;
            end
        end
    end

    reg [7:0] txbuf [0:2047];
    integer   txlen;

    // 按 A-S0 尾拍约定打拍（尾字节放高位 lane + 高位连续 TKEEP）
    task ax_send_a;
        input integer n;
        integer beat, i, nb, lane;
        begin
            beat = 0;
            while (beat * 8 < n) begin
                nb = n - beat * 8;
                if (nb > 8) nb = 8;
                @(posedge clk_a);
                a_rx_tdata <= 64'd0;
                a_rx_tkeep <= 8'd0;
                for (i = 0; i < nb; i = i + 1) begin
                    lane = 8 - nb + i;
                    a_rx_tdata[lane*8 +: 8] <= txbuf[beat*8 + i];
                    a_rx_tkeep[lane] <= 1'b1;
                end
                a_rx_tlast  <= ((beat + 1) * 8 >= n);
                a_rx_tvalid <= 1'b1;
                @(posedge clk_a);
   // 简化：rdy 恒真
                a_rx_tvalid <= 1'b0;
                beat = beat + 1;
            end
            @(posedge clk_a);
            a_rx_tvalid <= 1'b0;
            a_rx_tlast  <= 1'b0;
        end
    endtask

    task fill_pattern;
        input integer n;
        input integer seed;
        integer i;
        begin
            txlen = n;
            for (i = 0; i < n; i = i + 1) txbuf[i] = (seed + i) & 8'hFF;
        end
    endtask

    // ---------------- 主流程 ----------------
    integer i;
    integer base_frames, base_drops, base_bresp, base_beats;
    reg [15:0] saved_free;

    initial begin
        $display("==== TB_RELAY17 START ====");
        rst_n = 0;
        repeat (40) @(posedge clk_100m);
        rst_n = 1;
        repeat (40) @(posedge clk_100m);
        @(posedge clk_100m);

        // 等归零
        check("T0 free_slots=128 @reset", (free_slots == 16'd128));

        // ---------------------------------------------------------------
        // T1 (R2/R4)：关门有数据 —— 写入 DDR、不启动 SFPB 发送
        // ---------------------------------------------------------------
        fill_pattern(1000, 1);
        base_frames = 0;
        ax_send_a(1000);
        repeat (400) @(posedge clk_a);
        check("T1a wr_frames=1", (wr_frames == 32'd1));
        check("T1b ddr_wr_beats>0", (ddr_wr_beats > 32'd0));
        check("T1c no SFPB frame while gate closed", (b_rxframes == 0));
        check("T1d free_slots=127", (free_slots == 16'd127));
        $display("DBG_DDR mem[0..7]=%02h %02h %02h %02h %02h %02h %02h %02h (want 01 02 03 04 05 06 07 08)",
                 dut.u_ram.mem[0], dut.u_ram.mem[1], dut.u_ram.mem[2], dut.u_ram.mem[3],
                 dut.u_ram.mem[4], dut.u_ram.mem[5], dut.u_ram.mem[6], dut.u_ram.mem[7]);

        // ---------------------------------------------------------------
        // T4 先行：坏 BRESP ⇒ 不发布、槽归还、计错
        // ---------------------------------------------------------------
        inject_err = 1;
        base_bresp = bresp_err;
        fill_pattern(500, 7);
        ax_send_a(500);
        repeat (400) @(posedge clk_a);
        inject_err = 0;
        check("T4a bresp_err incremented", (bresp_err > base_bresp));
        check("T4b no descriptor published (wr_frames unchanged)", (wr_frames == 32'd1));
        check("T4c free_slots back to 127", (free_slots == 16'd127));

        // ---------------------------------------------------------------
        // T5 (R4)：预算不足 ⇒ 不放行
        //  budget+guard 远大于开窗 tick 数，门开着也不应启动
        // ---------------------------------------------------------------
        cfg_open_ms  = 32'd1;        // 1 ms ⇒ 156250 tick
        cfg_budget   = 32'd900000;   // > 窗口
        cfg_guard    = 32'd1000;
        @(posedge clk_100m); p_open <= 1'b1; @(posedge clk_100m); p_open <= 1'b0;
        repeat (800) @(posedge clk_b);
        check("T5a gate_active", gate_active);
        check("T5b no start under insufficient budget", (b_rxframes == 0));
        // 关门
        @(posedge clk_100m); p_close <= 1'b1; @(posedge clk_100m); p_close <= 1'b0;
        repeat (100) @(posedge clk_b);

        // ---------------------------------------------------------------
        // T6 (R2/R4)：正常开窗 ⇒ 已驻留帧发出，字节一致，槽归还
        // ---------------------------------------------------------------
        cfg_budget = 32'd100;
        cfg_guard  = 32'd10;
        cfg_open_ms = 32'd5;         // 5 ms 足够
        @(posedge clk_100m); p_open <= 1'b1; @(posedge clk_100m); p_open <= 1'b0;
        repeat (4000) @(posedge clk_b);
        check("T6a one SFPB frame received", (b_rxframes == 1));
        check("T6b frame length 1000", (b_lastlen == 1000));  // 长度在 monitor 里累计后清零
        begin : cmp_t6
            integer k; integer ok;
            ok = 1;
            for (k = 0; k < 1000; k = k + 1) begin
                if (b_rxbuf[k] !== ((1 + k) & 8'hFF)) begin
                    if (ok) $display("   T6C first mismatch k=%0d got=%02h want=%02h",
                                     k, b_rxbuf[k], ((1 + k) & 8'hFF));
                    ok = 0;
                end
            end
            check("T6c payload byte-exact", ok);
        end
        check("T6d slot reclaimed (free_slots=128)", (free_slots == 16'd128));
        @(posedge clk_100m); p_close <= 1'b1; @(posedge clk_100m); p_close <= 1'b0;
        repeat (100) @(posedge clk_b);

        // ---------------------------------------------------------------
        // T3 (R3 容量)：填满 128 槽后第 129 帧被拒（无覆盖）
        // ---------------------------------------------------------------
        base_drops = wr_drops;
        for (i = 0; i < 129; i = i + 1) begin
            fill_pattern(200, i);
            ax_send_a(200);
            repeat (80) @(posedge clk_a);
        end
        repeat (800) @(posedge clk_a);
        check("T3a 128 slots used", (free_slots == 16'd0));
        check("T3b drop counted on overflow", (wr_drops > base_drops));
        check("T3c wr_frames=1(T1)+128(T3)=129", (wr_frames == 32'd129));

        // 复位清空
        @(posedge clk_100m); p_reset <= 1'b1; @(posedge clk_100m); p_reset <= 1'b0;
        repeat (400) @(posedge clk_b);
        check("T3d reset clears slots", (free_slots == 16'd128));

        // ---------------------------------------------------------------
        // T7 (R3)：SFPC RX → GE1 TX 出口，且不写 DDR
        // ---------------------------------------------------------------
        base_beats = ddr_wr_beats;
        // 灌一帧 200 B 的「IPv4 数据报」到 SFPC RX
        fill_pattern(200, 55);
        txlen = 200;
        // 用 c_rx 通道发送
        begin : send_c
            integer beat2, i2, nb2, lane2;
            beat2 = 0;
            while (beat2 * 8 < 200) begin
                nb2 = 200 - beat2 * 8; if (nb2 > 8) nb2 = 8;
                @(posedge clk_c);
                c_rx_tdata <= 64'd0; c_rx_tkeep <= 8'd0;
                for (i2 = 0; i2 < nb2; i2 = i2 + 1) begin
                    lane2 = 8 - nb2 + i2;
                    c_rx_tdata[lane2*8 +: 8] <= txbuf[beat2*8 + i2];
                    c_rx_tkeep[lane2] <= 1'b1;
                end
                c_rx_tlast  <= ((beat2 + 1) * 8 >= 200);
                c_rx_tvalid <= 1'b1;
                @(posedge clk_c);
                c_rx_tvalid <= 1'b0;
                beat2 = beat2 + 1;
            end
        end
        repeat (3000) @(posedge clk_mac);
        check("T7a outlet frame egressed on GE1 TX", (outlet_frames >= 32'd1));
        check("T7b DDR write beats unchanged (structural isolation)", (ddr_wr_beats == base_beats));

        // ---------------------------------------------------------------
        // T8 (R3)：GE1 RX 反向 ACK → SFPC TX
        // ---------------------------------------------------------------
        base_frames = 0;
        // 构造一个最小 IPv4/UDP 帧：dst MAC=板 B MAC，EtherType 0x0800
        begin : send_eth
            integer j;
            reg [7:0] f [0:63];
            integer n;
            integer sum32;
            reg [15:0] csum;
            reg [31:0] crc;
            integer k2;

            // Ethernet + IPv4 + UDP = 60 B??? 4 B FCS ????? 64 B
            f[0]=8'h02; f[1]=8'h00; f[2]=8'h00; f[3]=8'h00; f[4]=8'h0B; f[5]=8'h01;
            f[6]=8'hA8; f[7]=8'h2B; f[8]=8'hDD; f[9]=8'h76; f[10]=8'hDF; f[11]=8'hA2;
            f[12]=8'h08; f[13]=8'h00;
            f[14]=8'h45; f[15]=8'h00; f[16]=8'h00; f[17]=8'd46;
            f[18]=8'h00; f[19]=8'h01; f[20]=8'h00; f[21]=8'h00;
            f[22]=8'h40; f[23]=8'h11; f[24]=8'h00; f[25]=8'h00;
            f[26]=8'd10; f[27]=8'd10; f[28]=8'd0;  f[29]=8'd2;
            f[30]=8'd10; f[31]=8'd10; f[32]=8'd0;  f[33]=8'd12;
            // IPv4 header checksum???? 20 B ??
            sum32 = 0;
            for (k2 = 0; k2 < 10; k2 = k2 + 1)
                sum32 = sum32 + {f[14+k2*2], f[15+k2*2]};
            while (sum32 > 32'h0000FFFF)
                sum32 = (sum32 & 32'h0000FFFF) + ((sum32 >> 16) & 32'h0000FFFF);
            csum = ~sum32[15:0];
            f[24] = csum[15:8];
            f[25] = csum[7:0];
            // UDP
            f[34]=8'hB7; f[35]=8'h99; f[36]=8'hB7; f[37]=8'h99;
            f[38]=8'h00; f[39]=8'd26; f[40]=8'h00; f[41]=8'h00;
            for (j = 0; j < 18; j = j + 1) f[42+j] = 8'hA0 + j[7:0];
            n = 60;
            // Ethernet FCS?CRC32?????????????
            crc = 32'hFFFFFFFF;
            for (j = 0; j < n; j = j + 1) begin
                crc = crc ^ {24'd0, f[j]};
                for (k2 = 0; k2 < 8; k2 = k2 + 1)
                    crc = crc[0] ? ((crc >> 1) ^ 32'hEDB88320) : (crc >> 1);
            end
            crc = ~crc;
            for (j = 0; j < 7; j = j + 1) begin
                @(posedge clk_mac); gmii_rxd <= 8'h55; gmii_rx_dv <= 1'b1;
            end
            @(posedge clk_mac); gmii_rxd <= 8'hD5; gmii_rx_dv <= 1'b1;
            for (j = 0; j < n; j = j + 1) begin
                @(posedge clk_mac); gmii_rxd <= f[j]; gmii_rx_dv <= 1'b1;
            end
            @(posedge clk_mac); gmii_rxd <= crc[7:0];   gmii_rx_dv <= 1'b1;
            @(posedge clk_mac); gmii_rxd <= crc[15:8];  gmii_rx_dv <= 1'b1;
            @(posedge clk_mac); gmii_rxd <= crc[23:16]; gmii_rx_dv <= 1'b1;
            @(posedge clk_mac); gmii_rxd <= crc[31:24]; gmii_rx_dv <= 1'b1;
            @(posedge clk_mac); gmii_rx_dv <= 1'b0; gmii_rxd <= 8'h00;
        end
        repeat (2000) @(posedge clk_c);
        check("T8a reverse frame appeared on SFPC TX", (c_txframes >= 1));

        // ---------------------------------------------------------------
        // T9 (R4 回归 · PC1 #28 复现项 2)：关门驻留 59 帧，单次开门全部放行
        //   PC1 实测：59 帧驻留后一次开门只放出首帧、58 个 DATA 槽仍占用；
        //   根因是提示许可用单拍脉冲而非四相电平握手。
        // ---------------------------------------------------------------
        begin : t9
            integer k9, j9;
            integer base_wr9, base_rx9;

            // T9 必须从干净状态起跑：前面用例（尤其 T3 的 128 槽压满）会在
            // 描述符 FIFO 里留下陈旧描述符，开门时会被一起放行，把 59 帧的
            // 判据污染成 59+128。这里做一次整机复位。
            rst_n = 0;
            repeat (40) @(posedge clk_100m);
            rst_n = 1;
            repeat (400) @(posedge clk_100m);

            base_wr9 = wr_frames;
            base_rx9 = t9_frames;

            for (k9 = 0; k9 < 59; k9 = k9 + 1) begin
                for (j9 = 0; j9 < 200; j9 = j9 + 1)
                    txbuf[j9] = ((k9 * 7) + j9) & 8'hFF;
                ax_send_a(200);
                repeat (40) @(posedge clk_a);
            end
            repeat (3000) @(posedge clk_a);

            check("T9a 59 frames resident", ((wr_frames - base_wr9) == 59));
            check("T9b free slots = 128-59", (free_slots == 16'd69));
            check("T9c zero read-out while closed", (t9_frames == base_rx9));

            t9_arm       = 1;
            cfg_budget   = 32'd100;
            cfg_guard    = 32'd10;
            cfg_open_ms  = 32'd50;
            @(posedge clk_100m); p_open <= 1'b1; @(posedge clk_100m); p_open <= 1'b0;
            repeat (30000) @(posedge clk_b);

            check("T9d one open released all 59", (t9_frames == 59));
            check("T9e payload byte-exact (59x200 B)", (t9_mismatch == 0));
            check("T9f all slots reclaimed", (free_slots == 16'd128));
            $display("   T9 detail: frames=%0d mismatch=%0d free=%0d",
                     t9_frames, t9_mismatch, free_slots);
            t9_arm = 0;
            @(posedge clk_100m); p_close <= 1'b1; @(posedge clk_100m); p_close <= 1'b0;
            repeat (200) @(posedge clk_b);
        end

        repeat (200) @(posedge clk_a);
        $display("==== TB_RELAY17 DONE tests=%0d errors=%0d ====", tests, errors);
        if (errors == 0) $display("TB_RESULT: PASS");
        else             $display("TB_RESULT: FAIL");
        $finish;
    end

    // 看门狗
    initial begin
        #20000000;   // 20 ms
        $display("TB_TIMEOUT");
        $display("TB_RESULT: FAIL");
        $finish;
    end

endmodule
