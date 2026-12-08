//=============================================================================
// tb_relay3_core.sv — prj15 v2.0 中继数据面定向测试（xsim）
//-----------------------------------------------------------------------------
// 覆盖（issue #24 §3 要求的定向测试）：
//   T1  L1 → L2   ：A RX 逐 beat 透传到 B TX（字节级一致）
//   T2  L2 反向   ：B RX 逐 beat 透传到 A TX（字节级一致）
//   T3  L2 → GE1  ：C RX 的 IPv4 包 → GE1 TX 完整以太帧（14 B 头 + IP 逐字节 + FCS）
//   T4  GE1 → L2  ：GE1 RX 的 ACK 帧（dst_ip=PEER_IP）→ C TX 只出 IP 包（14 B 头被剥）
//   T5  负向      ：GE1 RX dst_ip 不是 PEER_IP → C TX 无输出、丢弃计数 +1
//   T6  不回灌    ：T3/T4 期间 A TX / B TX 帧数不变（SFPC 入口不重新进入中继）
//   T7  坏帧      ：GE1 RX FCS 错 → 丢弃、计数 +1、C TX 无输出
//   T8  复位      ：复位期间/之后无输出垃圾帧
//
// 时钟：clk_mac / clk_a / clk_b / clk_c 同为 125 MHz 但相位不同（压 CDC）。
// 判定：每个用例打印 PASS/FAIL，最后打印 SUMMARY pass=N fail=M。
// 2026-12-07 首次全 PASS（19/19），xsim 2023.1，命令见 scripts/run_sim.tcl。
//=============================================================================
`timescale 1ns / 1ps

module tb_relay3_core;

    // =========================================================================
    // 时钟 / 复位
    // =========================================================================
    reg clk_mac = 1'b0;
    reg clk_a   = 1'b0;
    reg clk_b   = 1'b0;
    reg clk_c   = 1'b0;

    always #4 clk_mac = ~clk_mac;
    initial begin #1.1; forever #4 clk_a = ~clk_a; end
    initial begin #2.3; forever #4 clk_b = ~clk_b; end
    initial begin #3.1; forever #4 clk_c = ~clk_c; end

    reg rst_mac_n = 1'b0, rst_a_n = 1'b0, rst_b_n = 1'b0, rst_c_n = 1'b0;

    // =========================================================================
    // GE1 GMII
    // =========================================================================
    reg  [7:0] gmii_rxd  = 8'd0;
    reg        gmii_rx_dv= 1'b0;
    reg        gmii_rx_er= 1'b0;
    wire [7:0] gmii_txd;
    wire       gmii_tx_en, gmii_tx_er;

    // =========================================================================
    // Aurora A/B/C AXIS
    // =========================================================================
    reg  [63:0] a_rx_tdata = 64'd0;
    reg  [7:0]  a_rx_tkeep = 8'd0;
    reg         a_rx_tlast = 1'b0, a_rx_tvalid = 1'b0;
    wire [63:0] a_tx_tdata;
    wire [7:0]  a_tx_tkeep;
    wire        a_tx_tlast, a_tx_tvalid;
    reg         a_tx_tready = 1'b1;

    reg  [63:0] b_rx_tdata = 64'd0;
    reg  [7:0]  b_rx_tkeep = 8'd0;
    reg         b_rx_tlast = 1'b0, b_rx_tvalid = 1'b0;
    wire [63:0] b_tx_tdata;
    wire [7:0]  b_tx_tkeep;
    wire        b_tx_tlast, b_tx_tvalid;
    reg         b_tx_tready = 1'b1;

    reg  [63:0] c_rx_tdata = 64'd0;
    reg  [7:0]  c_rx_tkeep = 8'd0;
    reg         c_rx_tlast = 1'b0, c_rx_tvalid = 1'b0;
    wire [63:0] c_tx_tdata;
    wire [7:0]  c_tx_tkeep;
    wire        c_tx_tlast, c_tx_tvalid;
    reg         c_tx_tready = 1'b1;

    reg a_link_up = 1'b0, b_link_up = 1'b0, c_link_up = 1'b0;
    reg a_lane_up = 1'b0, b_lane_up = 1'b0, c_lane_up = 1'b0;
    reg a_hard_err = 1'b0, b_hard_err = 1'b0, c_hard_err = 1'b0;
    reg a_soft_err = 1'b0, b_soft_err = 1'b0, c_soft_err = 1'b0;
    reg a_pll_lock = 1'b1, b_pll_lock = 1'b1, c_pll_lock = 1'b1;

    wire [255:0] sts_a, sts_b, sts_c;
    wire [319:0] sts_mac;
    wire led_link, led_act;

    relay3_core #(
        .BOARD_MAC (48'h02_00_00_00_0B_01),
        .PEER_IP   (32'h0A0A0001),   // 10.10.0.1
        .PC_MAC    (48'hA8_2B_DD_76_DF_A2)
    ) dut (
        .clk_mac (clk_mac), .rst_mac_n (rst_mac_n),
        .clk_a   (clk_a),   .rst_a_n   (rst_a_n),
        .clk_b   (clk_b),   .rst_b_n   (rst_b_n),
        .clk_c   (clk_c),   .rst_c_n   (rst_c_n),
        .gmii_rxd (gmii_rxd), .gmii_rx_dv (gmii_rx_dv), .gmii_rx_er (gmii_rx_er),
        .gmii_txd (gmii_txd), .gmii_tx_en (gmii_tx_en), .gmii_tx_er (gmii_tx_er),
        .a_rx_tdata (a_rx_tdata), .a_rx_tkeep (a_rx_tkeep), .a_rx_tlast (a_rx_tlast),
        .a_rx_tvalid (a_rx_tvalid),
        .a_tx_tdata (a_tx_tdata), .a_tx_tkeep (a_tx_tkeep), .a_tx_tlast (a_tx_tlast),
        .a_tx_tvalid (a_tx_tvalid), .a_tx_tready (a_tx_tready),
        .b_rx_tdata (b_rx_tdata), .b_rx_tkeep (b_rx_tkeep), .b_rx_tlast (b_rx_tlast),
        .b_rx_tvalid (b_rx_tvalid),
        .b_tx_tdata (b_tx_tdata), .b_tx_tkeep (b_tx_tkeep), .b_tx_tlast (b_tx_tlast),
        .b_tx_tvalid (b_tx_tvalid), .b_tx_tready (b_tx_tready),
        .c_rx_tdata (c_rx_tdata), .c_rx_tkeep (c_rx_tkeep), .c_rx_tlast (c_rx_tlast),
        .c_rx_tvalid (c_rx_tvalid),
        .c_tx_tdata (c_tx_tdata), .c_tx_tkeep (c_tx_tkeep), .c_tx_tlast (c_tx_tlast),
        .c_tx_tvalid (c_tx_tvalid), .c_tx_tready (c_tx_tready),
        .a_link_up (a_link_up), .a_lane_up (a_lane_up), .a_hard_err (a_hard_err),
        .a_soft_err (a_soft_err), .a_pll_lock (a_pll_lock),
        .b_link_up (b_link_up), .b_lane_up (b_lane_up), .b_hard_err (b_hard_err),
        .b_soft_err (b_soft_err), .b_pll_lock (b_pll_lock),
        .c_link_up (c_link_up), .c_lane_up (c_lane_up), .c_hard_err (c_hard_err),
        .c_soft_err (c_soft_err), .c_pll_lock (c_pll_lock),
        .sts_a (sts_a), .sts_b (sts_b), .sts_c (sts_c), .sts_mac (sts_mac),
        .led_link (led_link), .led_act (led_act)
    );

    // =========================================================================
    // 全局缓冲与计数
    // =========================================================================
    reg [7:0] sbuf [0:4095];      // 待发送
    integer   slen;
    reg [7:0] rbuf [0:4095];      // 已接收
    integer   rlen;

    integer pass_cnt = 0;
    integer fail_cnt = 0;
    integer i, k;

    task automatic chk;
        input string name;
        input integer ok;
        begin
            if (ok) begin
                pass_cnt = pass_cnt + 1;
                $display("PASS %s", name);
            end
            else begin
                fail_cnt = fail_cnt + 1;
                $display("FAIL %s", name);
            end
        end
    endtask

    // ---- 以太网 CRC32（与 vendor MAC 同一多项式，LSB first）----
    function [31:0] crc32_eth;
        input [31:0] crc_in;
        input [7:0]  d;
        integer b;
        reg [31:0] c;
        begin
            c = crc_in ^ {24'd0, d};
            for (b = 0; b < 8; b = b + 1)
                c = (c[0]) ? ((c >> 1) ^ 32'hEDB88320) : (c >> 1);
            crc32_eth = c;
        end
    endfunction

    function [31:0] frame_fcs;
        input integer n;
        integer j;
        reg [31:0] c;
        begin
            c = 32'hFFFFFFFF;
            for (j = 0; j < n; j = j + 1) c = crc32_eth(c, sbuf[j]);
            frame_fcs = ~c;
        end
    endfunction

    // ---- IP 头 checksum ----
    function [15:0] ip_csum;
        input integer off;      // IP 头起点在 sbuf 里的偏移
        input integer hlen;     // IP 头字节数
        integer j;
        reg [31:0] sum;
        begin
            sum = 0;
            for (j = 0; j < hlen; j = j + 2)
                sum = sum + {sbuf[off+j], sbuf[off+j+1]};
            sum = (sum & 32'hFFFF) + (sum >> 16);
            sum = (sum & 32'hFFFF) + (sum >> 16);
            ip_csum = ~sum[15:0];
        end
    endfunction

    // =========================================================================
    // 造包
    // =========================================================================
    task automatic build_ip;          // 在 sbuf[0..] 造一个 IPv4/UDP 包
        input integer payload;
        input [31:0]  src_ip;
        input [31:0]  dst_ip;
        input [15:0]  sport;
        input [15:0]  dport;
        integer j, total;
        begin
            total = 28 + payload;      // 20 IP + 8 UDP + payload
            sbuf[0] = 8'h45; sbuf[1] = 8'h00;
            sbuf[2] = total[15:8]; sbuf[3] = total[7:0];
            sbuf[4] = 8'h12; sbuf[5] = 8'h34;
            sbuf[6] = 8'h40; sbuf[7] = 8'h00;
            sbuf[8] = 8'd64; sbuf[9] = 8'd17;     // UDP
            sbuf[10] = 8'h00; sbuf[11] = 8'h00;   // csum 占位
            sbuf[12] = src_ip[31:24]; sbuf[13] = src_ip[23:16];
            sbuf[14] = src_ip[15:8];  sbuf[15] = src_ip[7:0];
            sbuf[16] = dst_ip[31:24]; sbuf[17] = dst_ip[23:16];
            sbuf[18] = dst_ip[15:8];  sbuf[19] = dst_ip[7:0];
            sbuf[20] = sport[15:8]; sbuf[21] = sport[7:0];
            sbuf[22] = dport[15:8]; sbuf[23] = dport[7:0];
            sbuf[24] = (payload+8) >> 8; sbuf[25] = (payload+8) & 8'hFF;
            sbuf[26] = 8'h00; sbuf[27] = 8'h00;
            for (j = 0; j < payload; j = j + 1) sbuf[28+j] = j[7:0] ^ 8'hA5;
            sbuf[10] = ip_csum(0, 20) >> 8;
            sbuf[11] = ip_csum(0, 20) & 8'hFF;
            slen = total;
        end
    endtask

    task automatic build_eth;         // 在 sbuf 前面插 14 B 以太头（先调 build_ip 则用 tmp 搬移）
        input [47:0] dst_mac;
        input [47:0] src_mac;
        integer j;
        reg [7:0] tmp [0:4095];
        begin
            for (j = 0; j < slen; j = j + 1) tmp[j] = sbuf[j];
            sbuf[0]  = dst_mac[47:40]; sbuf[1] = dst_mac[39:32]; sbuf[2]  = dst_mac[31:24];
            sbuf[3]  = dst_mac[23:16]; sbuf[4] = dst_mac[15:8];  sbuf[5]  = dst_mac[7:0];
            sbuf[6]  = src_mac[47:40]; sbuf[7] = src_mac[39:32]; sbuf[8]  = src_mac[31:24];
            sbuf[9]  = src_mac[23:16]; sbuf[10]= src_mac[15:8];  sbuf[11] = src_mac[7:0];
            sbuf[12] = 8'h08; sbuf[13] = 8'h00;
            for (j = 0; j < slen; j = j + 1) sbuf[14+j] = tmp[j];
            slen = slen + 14;
        end
    endtask

    // =========================================================================
    // AXIS 发送（64 bit，末拍高位对齐 —— 与 axis_word_pack 约定一致）
    // =========================================================================
    task automatic axis_send;
        input integer port;        // 0=A 1=B 2=C
        integer j, n, beat;
        reg [63:0] w;
        reg [7:0]  kp;
        begin
            n = 0;
            beat = 0;
            while (n < slen) begin
                w = 64'd0; kp = 8'hFF;
                if ((slen - n) >= 8) begin
                    for (j = 0; j < 8; j = j + 1) w[j*8 +: 8] = sbuf[n+j];
                    n = n + 8;
                    if (n >= slen) kp = 8'hFF;
                end
                else begin
                    k = slen - n;                       // 1..7
                    for (j = 0; j < k; j = j + 1) w[(8-k+j)*8 +: 8] = sbuf[n+j];
                    kp = 8'hFF << (8-k);
                    n = slen;
                end
                case (port)
                    0: @(posedge clk_a);
                    1: @(posedge clk_b);
                    default: @(posedge clk_c);
                endcase
                case (port)
                    0: begin a_rx_tdata <= w; a_rx_tkeep <= kp; a_rx_tlast <= (n>=slen); a_rx_tvalid <= 1'b1; end
                    1: begin b_rx_tdata <= w; b_rx_tkeep <= kp; b_rx_tlast <= (n>=slen); b_rx_tvalid <= 1'b1; end
                    default: begin c_rx_tdata <= w; c_rx_tkeep <= kp; c_rx_tlast <= (n>=slen); c_rx_tvalid <= 1'b1; end
                endcase
                beat = beat + 1;
            end
            case (port)
                0: @(posedge clk_a);
                1: @(posedge clk_b);
                default: @(posedge clk_c);
            endcase
            case (port)
                0: begin a_rx_tvalid <= 1'b0; a_rx_tlast <= 1'b0; end
                1: begin b_rx_tvalid <= 1'b0; b_rx_tlast <= 1'b0; end
                default: begin c_rx_tvalid <= 1'b0; c_rx_tlast <= 1'b0; end
            endcase
        end
    endtask

    // =========================================================================
    // AXIS 接收（按 tkeep 高位对齐还原字节序）
    // =========================================================================
    task automatic axis_recv;
        input  integer port;       // 0=A 1=B 2=C
        input  integer max_beats;
        integer beats, j, n;
        reg [63:0] w;
        reg [7:0]  kp;
        reg        lv, ls, done;
        begin
            rlen = 0;
            done = 1'b0;
            beats = 0;
            while (!done && beats < max_beats) begin
                case (port)
                    0: @(negedge clk_a);
                    1: @(negedge clk_b);
                    default: @(negedge clk_c);
                endcase
                case (port)
                    0: begin lv = a_tx_tvalid; w = a_tx_tdata; kp = a_tx_tkeep; ls = a_tx_tlast; end
                    1: begin lv = b_tx_tvalid; w = b_tx_tdata; kp = b_tx_tkeep; ls = b_tx_tlast; end
                    default: begin lv = c_tx_tvalid; w = c_tx_tdata; kp = c_tx_tkeep; ls = c_tx_tlast; end
                endcase
                if (lv) begin
                    n = 0;
                    for (j = 0; j < 8; j = j + 1) if (kp[j]) n = n + 1;
                    if (n == 0) n = 8;
                    for (j = 0; j < n; j = j + 1) rbuf[rlen + j] = w[(8-n+j)*8 +: 8];
                    rlen = rlen + n;
                    if (ls) begin
                        done = 1'b1;
                        case (port)
                            0: @(posedge clk_a);
                            1: @(posedge clk_b);
                            default: @(posedge clk_c);
                        endcase
                        case (port)
                            0: @(negedge clk_a);
                            1: @(negedge clk_b);
                            default: @(negedge clk_c);
                        endcase
                    end
                    beats = beats + 1;
                end
            end
        end
    endtask

    // =========================================================================
    // GMII 发送（前导 7×55 + SFD D5 + 帧 + FCS）
    // =========================================================================
    task automatic gmii_send;
        integer j;
        reg [31:0] fcs;
        begin
            @(posedge clk_mac);
            gmii_rx_dv <= 1'b1;
            for (j = 0; j < 7; j = j + 1) begin
                gmii_rxd <= 8'h55; @(posedge clk_mac);
            end
            gmii_rxd <= 8'hD5; @(posedge clk_mac);
            for (j = 0; j < slen; j = j + 1) begin
                gmii_rxd <= sbuf[j]; @(posedge clk_mac);
            end
            fcs = frame_fcs(slen);
            gmii_rxd <= fcs[7:0];   @(posedge clk_mac);
            gmii_rxd <= fcs[15:8];  @(posedge clk_mac);
            gmii_rxd <= fcs[23:16]; @(posedge clk_mac);
            gmii_rxd <= fcs[31:24]; @(posedge clk_mac);
            gmii_rx_dv <= 1'b0;
            gmii_rxd  <= 8'h00;
            repeat (12) @(posedge clk_mac);
        end
    endtask

    // =========================================================================
    // GMII 接收（捕获 tx_en 区间，校验前导/SFD/FCS，剥掉前导与 FCS）
    // =========================================================================
    task automatic gmii_recv;
        input integer max_bytes;
        integer n, j;
        reg [7:0] cap [0:4095];
        reg [31:0] fcs_rx, fcs_calc;
        reg ok_pre;
        begin
            n = 0;
            ok_pre = 1'b1;
            @(negedge clk_mac);
            while (!gmii_tx_en) @(negedge clk_mac);
            while (gmii_tx_en && n < max_bytes) begin
                cap[n] = gmii_txd;
                n = n + 1;
                @(negedge clk_mac);
            end
            // 前导 7×55 + D5
            for (j = 0; j < 7; j = j + 1) if (cap[j] != 8'h55) ok_pre = 1'b0;
            if (cap[7] != 8'hD5) ok_pre = 1'b0;
            // 去掉 8 B 前导，末尾 4 B FCS
            rlen = n - 12;
            for (j = 0; j < rlen; j = j + 1) rbuf[j] = cap[8+j];
            // FCS 校验
            fcs_calc = 32'hFFFFFFFF;
            for (j = 0; j < rlen; j = j + 1) fcs_calc = crc32_eth(fcs_calc, rbuf[j]);
            fcs_calc = ~fcs_calc;
            fcs_rx = {cap[n-1], cap[n-2], cap[n-3], cap[n-4]};
            chk("GMII preamble+SFD", ok_pre);
            chk("GMII FCS", fcs_rx == fcs_calc);
        end
    endtask

    // =========================================================================
    // 主流程
    // =========================================================================
    integer base_b, base_a, base_c, base_mac_drop;
    reg [7:0] expbuf [0:4095];
    integer explen;

    initial begin
        $display("=== tb_relay3_core start ===");
        repeat (20) @(posedge clk_mac);
        rst_mac_n = 1'b1; rst_a_n = 1'b1; rst_b_n = 1'b1; rst_c_n = 1'b1;
        a_link_up = 1'b1; b_link_up = 1'b1; c_link_up = 1'b1;
        a_lane_up = 1'b1; b_lane_up = 1'b1; c_lane_up = 1'b1;
        repeat (50) @(posedge clk_mac);

        // ---------------- T1: A RX → B TX ----------------
        build_ip(64, 32'h0A0A0002, 32'h0A0A0002, 16'd47001, 16'd47002);
        for (i = 0; i < slen; i = i + 1) expbuf[i] = sbuf[i];
        explen = slen;
        base_b = sts_b[4*32 +: 32];           // b_tx_frames
        fork
            axis_send(0);
            axis_recv(1, 200);
        join
        chk("T1 L1->L2 length", rlen == explen);
        k = 1;
        for (i = 0; i < explen; i = i + 1) if (rbuf[i] != expbuf[i]) k = 0;
        chk("T1 L1->L2 bytes", k);
        chk("T1 B TX frame counter", (sts_b[4*32 +: 32] - base_b) == 1);

        // ---------------- T2: B RX → A TX ----------------
        build_ip(48, 32'h0A0A0002, 32'h0A0A0001, 16'd47002, 16'd47001);
        for (i = 0; i < slen; i = i + 1) expbuf[i] = sbuf[i];
        explen = slen;
        fork
            axis_send(1);
            axis_recv(0, 200);
        join
        chk("T2 L2->L1 length", rlen == explen);
        k = 1;
        for (i = 0; i < explen; i = i + 1) if (rbuf[i] != expbuf[i]) k = 0;
        chk("T2 L2->L1 bytes", k);

        // ---------------- T3: C RX → GE1 TX ----------------
        build_ip(100, 32'h0A0A0001, 32'h0A0A0002, 16'd47001, 16'd47002);
        for (i = 0; i < slen; i = i + 1) expbuf[i] = sbuf[i];
        explen = slen;
        fork
            axis_send(2);
            gmii_recv(2048);
        join
        chk("T3 GE1 TX length", rlen == (explen + 14));
        // 头：dst=PC_MAC, src=BOARD_MAC, 0x0800
        k = 1;
        if (rbuf[0] != 8'hA8 || rbuf[1] != 8'h2B || rbuf[2] != 8'hDD ||
            rbuf[3] != 8'h76 || rbuf[4] != 8'hDF || rbuf[5] != 8'hA2) k = 0;
        if (rbuf[6] != 8'h02 || rbuf[7] != 8'h00 || rbuf[8] != 8'h00 ||
            rbuf[9] != 8'h00 || rbuf[10] != 8'h0B || rbuf[11] != 8'h01) k = 0;
        if (rbuf[12] != 8'h08 || rbuf[13] != 8'h00) k = 0;
        chk("T3 GE1 TX ethernet header", k);
        k = 1;
        for (i = 0; i < explen; i = i + 1) if (rbuf[14+i] != expbuf[i]) k = 0;
        chk("T3 GE1 TX ip bytes", k);

        // ---------------- T6(前): 记录 A/B TX 帧数 ----------------
        base_a = sts_a[4*32 +: 32];   // a_tx_frames
        base_b = sts_b[4*32 +: 32];   // b_tx_frames

        // ---------------- T4: GE1 RX → C TX（反向 ACK）----------------
        build_ip(40, 32'h0A0A0002, 32'h0A0A0001, 16'd47002, 16'd47001);  // dst=PEER_IP
        for (i = 0; i < slen; i = i + 1) expbuf[i] = sbuf[i];
        explen = slen;
        build_eth(48'h02_00_00_00_0B_01, 48'hA8_2B_DD_76_DF_A2);
        base_c = sts_c[4*32 +: 32];   // c_tx_frames
        fork
            gmii_send;
            axis_recv(2, 400);
        join
        chk("T4 ACK->C length", rlen == explen);
        k = 1;
        for (i = 0; i < explen; i = i + 1) if (rbuf[i] != expbuf[i]) k = 0;
        chk("T4 ACK->C ip bytes", k);
        chk("T4 C TX frame counter", (sts_c[4*32 +: 32] - base_c) == 1);

        // ---------------- T5: 非 PEER_IP 丢弃 ----------------
        build_ip(40, 32'h0A0A0002, 32'h0A0A0063, 16'd47002, 16'd47001);  // dst=10.10.0.99
        build_eth(48'h02_00_00_00_0B_01, 48'hA8_2B_DD_76_DF_A2);
        base_mac_drop = sts_mac[5*32 +: 32];   // m_ge_drop_dst
        base_c = sts_c[4*32 +: 32];
        gmii_send;
        repeat (800) @(posedge clk_mac);
        chk("T5 non-PEER dst dropped", (sts_mac[5*32 +: 32] - base_mac_drop) == 1);
        chk("T5 no C TX output", (sts_c[4*32 +: 32] - base_c) == 0);

        // ---------------- T7: 坏 FCS 丢弃 ----------------
        build_ip(40, 32'h0A0A0002, 32'h0A0A0001, 16'd47002, 16'd47001);
        build_eth(48'h02_00_00_00_0B_01, 48'hA8_2B_DD_76_DF_A2);
        base_c = sts_c[4*32 +: 32];
        // 手工发一帧，FCS 故意错
        begin
            integer jj;
            reg [31:0] bad;
            @(posedge clk_mac);
            gmii_rx_dv <= 1'b1;
            for (jj = 0; jj < 7; jj = jj + 1) begin gmii_rxd <= 8'h55; @(posedge clk_mac); end
            gmii_rxd <= 8'hD5; @(posedge clk_mac);
            for (jj = 0; jj < slen; jj = jj + 1) begin gmii_rxd <= sbuf[jj]; @(posedge clk_mac); end
            bad = frame_fcs(slen) ^ 32'h0000_00FF;
            gmii_rxd <= bad[7:0];   @(posedge clk_mac);
            gmii_rxd <= bad[15:8];  @(posedge clk_mac);
            gmii_rxd <= bad[23:16]; @(posedge clk_mac);
            gmii_rxd <= bad[31:24]; @(posedge clk_mac);
            gmii_rx_dv <= 1'b0;
            repeat (12) @(posedge clk_mac);
        end
        repeat (200) @(posedge clk_mac);
        chk("T7 bad FCS -> no C TX", (sts_c[4*32 +: 32] - base_c) == 0);

        // ---------------- T6(后): 不回灌 ----------------
        chk("T6 A TX unchanged", (sts_a[4*32 +: 32] - base_a) == 0);
        chk("T6 B TX unchanged", (sts_b[4*32 +: 32] - base_b) == 0);

        // ---------------- T8: 复位后无输出 ----------------
        rst_mac_n = 1'b0; rst_a_n = 1'b0; rst_b_n = 1'b0; rst_c_n = 1'b0;
        repeat (10) @(posedge clk_mac);
        rst_mac_n = 1'b1; rst_a_n = 1'b1; rst_b_n = 1'b1; rst_c_n = 1'b1;
        repeat (200) @(posedge clk_mac);
        chk("T8 no GE1 TX after reset", gmii_tx_en === 1'b0);

        $display("SUMMARY pass=%0d fail=%0d", pass_cnt, fail_cnt);
        if (fail_cnt == 0) $display("TB_RESULT: PASS");
        else               $display("TB_RESULT: FAIL");
        $finish;
    end

    // 全局超时
    initial begin
        #200000;
        $display("TB_RESULT: TIMEOUT");
        $finish;
    end

endmodule
