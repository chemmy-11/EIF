// =============================================================================
// tb_gmii_traffic.v — GMII 字节流模型 + 逐字节计分板（双端仿真两端各一份）
// -----------------------------------------------------------------------------
// 这一侧对着 prj14_endpoint 的 GMII 口：
//   · 生成侧：把「A2 样包形态」的完整以太帧打到 DUT 的 gmii_rx（含前导/SFD/FCS），
//     每字节 1 拍，帧间隔 12 拍。—— 走的是真实 vendor axis_gmii_rx，
//     所以前导长度、SFD、FCS 校验、无 tready 这些约束都是真 MAC 在验。
//   · 观测侧：把 DUT 的 gmii_tx 解成帧，校验前导/SFD、FCS、长度、逐字节内容、
//     帧索引是否严格递增。
//
// 判据（任何一条不成立都记 err_cnt，并打印前若干条）
//   M1 前导 7×0x55 + SFD 0xD5
//   M2 FCS 与重算值一致
//   M3 IPv4 total_length 落在 [28, 2048]，且帧长足够容纳
//   M4 IPv4 头字段（version/IHL/TTL/proto/源 IP/目的 IP/头校验和/UDP 端口）正确
//   M5 IPv4 包逐字节等于按帧索引重算的期望值
//   M6 帧索引严格递增（丢帧允许，但收到的不许乱序/重复）
//
// 实现注意：生成与观测在同一个模块里，**所有临时量都必须是任务/命名块局部**。
//   先前版本把 L/index 等放在模块作用域，观测侧会在生成器循环中途把它们改掉
//   （`for (i=0;i<14+L;...)` 每轮重新求值），会得到极难定位的错帧。
// =============================================================================
// 注意：include 必须放在 module 内部。放在文件顶层会把 tb_prj14_pat.vh 的
//   reg/initial 声明落到 root scope，xvlog 报
//   ERROR: [VRFC 10-8386] root scope declaration is not allowed in Verilog 95/2K mode

`include "tb_cfg.vh"

module tb_gmii_traffic #(
    parameter [31:0]  LOCAL_IP  = 32'h0A0A0001,   // 本端板卡 IP（生成帧的目的 IP）
    parameter [31:0]  PEER_IP   = 32'h0A0A0002,   // 对端板卡 IP（被观测帧的目的 IP）
    parameter integer MODE      = 0,
    parameter integer TAG       = 0               // 打印前缀（0 = A 侧，1 = B 侧）
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        run,          // 1 = 开始注入
    input  wire        pause,        // 1 = 在两帧之间挂起
    input  wire [31:0] n_frames,

    // ---- 到 DUT 的 GMII RX ----
    output reg  [7:0]  g_rxd,
    output reg         g_rx_dv,
    output reg         g_rx_er,

    // ---- 从 DUT 的 GMII TX ----
    input  wire [7:0]  g_txd,
    input  wire        g_tx_en,
    input  wire        g_tx_er,

    output reg  [31:0] inj_cnt,
    output reg  [31:0] rx_cnt,
    output reg  [31:0] err_cnt,
    output reg         gen_done
);

`include "tb_prj14_pat.vh"

    localparam [47:0] BOARD_MAC = TAG == 0 ? 48'h020000000A01 : 48'h020000000B01;
    localparam [47:0] HOST_MAC = TAG == 0 ? 48'h083C03A02696 : 48'hA82BDD76DFA2;

    reg [7:0] gpp_tx [0:6143], gpp_rx [0:6143];
`ifdef DUAL_REPLAY
    initial begin
        $readmemh(TAG == 0 ? `GPP2_TX_A : `GPP2_TX_B, gpp_tx);
        $readmemh(TAG == 0 ? `GPP2_TX_B : `GPP2_TX_A, gpp_rx);
    end
`endif

    function integer ip_len(input integer frame_no);
        begin
            if (MODE == 3) ip_len = 1228;
            else           ip_len = tb_ip_len(frame_no);
        end
    endfunction

    localparam integer MAXBUF = 2200;

    reg [7:0] fbuf [0:MAXBUF-1];
    integer   sidx;
    reg       in_frame;
    integer   last_idx;
    reg       have_last;
    integer   ecnt;
    integer   gap;
    time first_tx, last_tx;
    reg [63:0] received_ip_bytes;

    // -------------------------------------------------------------------------
    // 生成侧
    // -------------------------------------------------------------------------
    reg [7:0] g_fb [0:MAXBUF-1];

    task send_frame(input integer fno, input integer damage);
        integer   i, k, L, total, pad, base;
        reg [31:0] c;
        begin
            if (MODE == 4) begin
                base = fno * 1536;
                total = {gpp_tx[base],gpp_tx[base+1]};
                L = total - 14;
                if ((^total) === 1'bx || total < 42 || total > 1514) $fatal(1,"Invalid captured frame length");
                for (i = 0; i < total; i = i + 1) g_fb[i] = gpp_tx[base+2+i];
            end else begin
                L = ip_len(fno);
                total = 14 + L;
                for (i = 0; i < 6; i = i + 1) begin
                    g_fb[i]   = BOARD_MAC[47-i*8 -: 8];
                    g_fb[i+6] = HOST_MAC[47-i*8 -: 8];
                end
                g_fb[12]= 8'h08; g_fb[13]= 8'h00;
                for (i = 0; i < L; i = i + 1)
                    g_fb[14+i] = tb_ip_byte(fno, L, LOCAL_IP, PEER_IP, i);
            end
            pad = total < 60 ? 60 - total : 0;

            case (damage)
                1: g_fb[5]  = g_fb[5] ^ 8'h20;  // wrong destination MAC
                2: g_fb[33] = 8'h63;            // wrong destination IPv4
                3: g_fb[14] = 8'h65;            // invalid IPv4 version
                default: ;
            endcase

            for (i = 0; i < pad; i = i + 1)
                g_fb[14+L+i] = 8'h00;

            // 前导 7×0x55 + SFD
            @(negedge clk);
            g_rx_er = 1'b0;
            for (k = 0; k < 7; k = k + 1) begin
                g_rxd = 8'h55; g_rx_dv = 1'b1;
                @(negedge clk);
            end
            g_rxd = 8'hD5; g_rx_dv = 1'b1;
            @(negedge clk);

            // 帧体 + 边发边算 FCS
            c = 32'hFFFFFFFF;
            for (i = 0; i < total + pad; i = i + 1) begin
                g_rxd = g_fb[i];
                c = tb_crc32_b(c, g_fb[i]);
                @(negedge clk);
            end
            c = c ^ 32'hFFFFFFFF;
            g_rxd = c[7:0];   @(negedge clk);
            g_rxd = c[15:8];  @(negedge clk);
            g_rxd = c[23:16]; @(negedge clk);
            g_rxd = c[31:24]; @(negedge clk);

            g_rx_dv = 1'b0; g_rxd = 8'h00;
            for (k = 0; k < 12; k = k + 1) @(negedge clk);   // IFG
            if (damage == 0) inj_cnt = inj_cnt + 1;
        end
    endtask

    initial begin : gen_blk
        integer fi;
        g_rxd = 8'h00; g_rx_dv = 1'b0; g_rx_er = 1'b0;
        inj_cnt = 32'd0; gen_done = 1'b0;
        wait (rst == 1'b0);
        while (!run) @(negedge clk);
        for (fi = 0; fi < n_frames; fi = fi + 1) begin
            while (pause) @(negedge clk);
            send_frame(fi,0);
        end
        if (MODE == 5) begin
            send_frame(1,1);
            send_frame(1,2);
            send_frame(1,3);
        end
        gen_done = 1'b1;
    end

    // -------------------------------------------------------------------------
    // 观测侧
    // -------------------------------------------------------------------------
`define TBMARK(code) \
    begin \
        err_cnt = err_cnt + 1; \
        if (ecnt < 8) begin \
            $display("[FAIL][%0d] %0s frames=%0d idx=%0d sidx=%0d L=%0d", \
                     TAG, code, rx_cnt, idx, sidx, L); \
            ecnt = ecnt + 1; \
        end \
    end

    task check_frame;
        integer   ii, o, L, idx, exp_len, base;
        reg [31:0] crc_c, fcs_rx;
        reg        bad;
        reg [7:0]  expected_byte;
        begin
            bad = 1'b0;
            L   = 0;
            idx = -1;
            if (sidx < 12) begin
                `TBMARK("SHORT")
            end else begin
                for (ii = 0; ii < 7; ii = ii + 1)
                    if (fbuf[ii] !== 8'h55) bad = 1'b1;
                if (fbuf[7] !== 8'hD5) bad = 1'b1;
                if (bad) `TBMARK("PREAMBLE")

                // FCS
                fcs_rx = {fbuf[sidx-1], fbuf[sidx-2], fbuf[sidx-3], fbuf[sidx-4]};
                crc_c  = 32'hFFFFFFFF;
                for (ii = 8; ii < sidx - 4; ii = ii + 1)
                    crc_c = tb_crc32_b(crc_c, fbuf[ii]);
                crc_c = crc_c ^ 32'hFFFFFFFF;
                if (crc_c !== fcs_rx) `TBMARK("FCS")

                // SFD, 14-byte Ethernet header, IPv4 packet, padding, FCS.
                if ({fbuf[8],fbuf[9],fbuf[10],fbuf[11],fbuf[12],fbuf[13]} !== HOST_MAC ||
                    {fbuf[14],fbuf[15],fbuf[16],fbuf[17],fbuf[18],fbuf[19]} !== BOARD_MAC ||
                    {fbuf[20],fbuf[21]} !== 16'h0800) `TBMARK("ETHERNET_HEADER")

                L   = {fbuf[24], fbuf[25]};
                idx = {fbuf[53], fbuf[52], fbuf[51], fbuf[50]};
                if (MODE == 4) begin
                    idx = rx_cnt;
                    base = idx * 1536;
                    exp_len = {gpp_rx[base],gpp_rx[base+1]};
                    exp_len = exp_len - 14;
                end else exp_len = ip_len(idx);
                if (L !== exp_len) begin
                    `TBMARK("IP_LENGTH")
                end else if (sidx != 12 + ((14 + L < 60) ? 60 : 14 + L)) begin
                    `TBMARK("WIRE_LENGTH")
                end else begin
                    for (o = 0; o < L; o = o + 1) begin
                        if (MODE == 4) expected_byte = gpp_rx[base+16+o];
                        else           expected_byte = tb_ip_byte(idx, L, PEER_IP, LOCAL_IP, o);
                        if (fbuf[22+o] !== expected_byte) begin
                            if (ecnt < 8)
                                $display("[FAIL][%0d] BYTE frame=%0d offset=%0d got=%02X expected=%02X",
                                         TAG, idx, o, fbuf[22+o], expected_byte);
                            `TBMARK("IP_BYTES")
                            o = L;
                        end
                    end
                    for (o = 22 + L; o < sidx - 4; o = o + 1)
                        if (fbuf[o] !== 8'h00) `TBMARK("PADDING")
                    if (MODE != 2 && idx !== rx_cnt) `TBMARK("SEQUENCE")
                    received_ip_bytes = received_ip_bytes + L;

                    // 索引严格递增
                    if (have_last && idx <= last_idx) `TBMARK("ORDER")
                    last_idx  = idx;
                    have_last = 1'b1;
                end
            end
            rx_cnt = rx_cnt + 1;
        end
    endtask

    always @(negedge clk) begin
        if (rst) begin
            sidx = 0; in_frame = 1'b0; rx_cnt = 32'd0; err_cnt = 32'd0;
            received_ip_bytes = 0; first_tx = 0; last_tx = 0; gap = 12;
            last_idx = -1; have_last = 1'b0; ecnt = 0;
        end else begin
            if (g_tx_en) begin
                if (!in_frame) begin
                    if (gap < 12) begin
                        $display("[FAIL][%0d] IFG %0d bytes", TAG, gap);
                        err_cnt = err_cnt + 1;
                    end
                    if (rx_cnt == 0) first_tx = $time;
                end
                gap = 0;
                if (sidx < MAXBUF) fbuf[sidx] = g_txd;
                sidx     = sidx + 1;
                in_frame = 1'b1;
                if (g_tx_er) err_cnt = err_cnt + 1;
            end else begin
                gap = gap + 1;
                if (in_frame) begin
                    check_frame;
                    last_tx = $time;
                    in_frame = 1'b0;
                    sidx     = 0;
                end
            end
        end
    end

endmodule
