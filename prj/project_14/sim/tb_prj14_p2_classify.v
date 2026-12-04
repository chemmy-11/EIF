// =============================================================================
// tb_prj14_p2_classify.v — P2 分类器自检（2026-12-03 重写，下降沿驱动）
// -----------------------------------------------------------------------------
// 上一版为什么假失败：`feeding = 1'b1` 与 `always @(posedge clk)` 落在**同一时间步**，
// DUT 在该沿上采到了过期的 s_tdata/s_tlast（追踪显示 T2 首字节是上一帧残留的 0x91，
// 且 pos 卡在 0 两拍），于是整帧错位一拍。旧版 176 处失败全部由此而来，
// 与被测模块无关。本版**所有任务级驱动只在下降沿**发生。
//
// 判据（对应模块头注释 E1–E9），每个负例只破坏一个条件
//   正例 P1 A2 样包形态 1200 / P2 最小 28 / P3 IHL=6 / P4 以太填充
//   负例 N1 ethertype / N2 端口 / N3 目的 IP / N4 协议 / N5 截断
//        N6 上游 tuser / N7 超长 / N8 背靠背
// =============================================================================
`timescale 1ns/1ps

module tb_prj14_p2_classify;

    localparam integer MAXF = 2400;

    reg clk = 1'b0;
    always #4.0 clk = ~clk;                 // 125 MHz
    reg rst = 1'b1;

    localparam [31:0] LOCAL_IP   = 32'h0A0A000B;    // 10.10.0.11
    localparam [31:0] PEER_IP    = 32'h0A0A0001;    // 10.10.0.1
    localparam [15:0] LOCAL_PORT = 16'd47001;

    reg  [7:0] s_tdata;
    reg        s_tvalid, s_tlast, s_tuser;
    wire [7:0] m_tdata;
    wire       m_tvalid, m_tlast, m_ok;
    wire [11:0] m_len;
    wire [15:0] keep_frames, drop_frames, drop_trunc, drop_filter;

    prj14_p2_classify #(.MAX_PAYLOAD(2048), .UDP_PROTO(8'd17)) u_dut (
        .clk           (clk),
        .rst           (rst),
        .enable        (1'b1),
        .cfg_dst_mac(48'h020000000A01), .cfg_local_ip  (LOCAL_IP),
        .cfg_local_port(LOCAL_PORT),
        .cfg_ethertype (16'h0800),
        .s_tdata       (s_tdata),
        .s_tvalid      (s_tvalid),
        .s_tlast       (s_tlast),
        .s_tuser       (s_tuser),
        .m_tdata       (m_tdata),
        .m_tvalid      (m_tvalid),
        .m_tlast       (m_tlast),
        .m_ok          (m_ok),
        .m_len         (m_len),
        .keep_frames   (keep_frames),
        .drop_frames   (drop_frames),
        .drop_trunc    (drop_trunc),
        .drop_filter   (drop_filter)
    );

    // -------------------------------------------------------------------------
    // 帧构造
    // -------------------------------------------------------------------------
    reg [7:0] fbuf [0:MAXF-1];
    integer   flen;
    integer   iplen;

    task build_udp_frame(
        input integer udp_pl,
        input integer ihl,
        input [15:0]  et,
        input [7:0]   proto,
        input [31:0]  dst_ip,
        input [15:0]  dst_port,
        input integer pad
    );
        integer i, iph, nb;
        begin
            iph   = ihl * 4;
            iplen = iph + 8 + udp_pl;
            flen  = 14 + iplen + pad;

            // 先把整帧擦成 0，避免上一帧的残留混进来
            for (i = 0; i < MAXF; i = i + 1) fbuf[i] = 8'h00;

            fbuf[0]=8'h02; fbuf[1]=8'h00; fbuf[2]=8'h00;
            fbuf[3]=8'h00; fbuf[4]=8'h0A; fbuf[5]=8'h01;
            fbuf[6]=8'h02; fbuf[7]=8'h00; fbuf[8]=8'h00;
            fbuf[9]=8'h00; fbuf[10]=8'h0B; fbuf[11]=8'h01;
            fbuf[12]=et[15:8]; fbuf[13]=et[7:0];

            fbuf[14] = {4'h4, ihl[3:0]};
            fbuf[15] = 8'h00;
            fbuf[16] = iplen[15:8];
            fbuf[17] = iplen[7:0];
            fbuf[18] = 8'h12; fbuf[19] = 8'h34;
            fbuf[20] = 8'h00; fbuf[21] = 8'h00;
            fbuf[22] = 8'd64;
            fbuf[23] = proto;
            fbuf[24] = 8'h00; fbuf[25] = 8'h00;
            fbuf[26]=PEER_IP[31:24]; fbuf[27]=PEER_IP[23:16];
            fbuf[28]=PEER_IP[15:8];  fbuf[29]=PEER_IP[7:0];
            fbuf[30]=dst_ip[31:24];  fbuf[31]=dst_ip[23:16];
            fbuf[32]=dst_ip[15:8];   fbuf[33]=dst_ip[7:0];

            for (i = 34; i < 14 + iph; i = i + 1) fbuf[i] = 8'h01;   // IPv4 选项

            nb = 14 + iph;
            fbuf[nb]   = 8'hB7; fbuf[nb+1] = 8'h79;                  // src port
            fbuf[nb+2] = dst_port[15:8]; fbuf[nb+3] = dst_port[7:0];
            fbuf[nb+4] = (8 + udp_pl) >> 8; fbuf[nb+5] = (8 + udp_pl) & 8'hFF;
            fbuf[nb+6] = 8'h00; fbuf[nb+7] = 8'h00;

            for (i = 0; i < udp_pl; i = i + 1) fbuf[nb+8+i] = 8'h40 + (i * 11);

            for (i = 0; i < pad; i = i + 1) fbuf[14+iplen+i] = 8'hEE;
        end
    endtask

    // -------------------------------------------------------------------------
    // 输入源（分类器无 tready，每拍都是传输）
    // -------------------------------------------------------------------------
    reg        feeding = 1'b0;
    reg [15:0] sidx    = 16'd0;
    reg [15:0] slen    = 16'd0;
    reg        stuser  = 1'b0;

    always @* begin
        s_tvalid = feeding;
        s_tdata  = fbuf[sidx];
        s_tlast  = feeding && (sidx == slen - 16'd1);
        s_tuser  = stuser;
    end

    always @(posedge clk) begin
        if (feeding) begin
            if (sidx == slen - 16'd1) feeding <= 1'b0;
            else                      sidx    <= sidx + 16'd1;
        end
    end

    // -------------------------------------------------------------------------
    // 输出采集
    // -------------------------------------------------------------------------
    reg [7:0]  obuf [0:MAXF-1];
    reg [15:0] ocnt = 16'd0;
    reg        o_done = 1'b0;
    reg        o_ok   = 1'b0;
    reg [11:0] o_len  = 12'd0;
    reg [15:0] o_total = 16'd0;

    always @(posedge clk) begin
        if (m_tvalid) begin
            if (ocnt < MAXF) obuf[ocnt] <= m_tdata;
            ocnt <= ocnt + 16'd1;
        end
        if (m_tlast) begin
            o_ok    <= m_ok;
            o_len   <= m_len;
            o_total <= ocnt + (m_tvalid ? 16'd1 : 16'd0);
            o_done  <= 1'b1;
        end
    end

    // -------------------------------------------------------------------------
    // 用例驱动
    // -------------------------------------------------------------------------
    integer fail_cnt = 0;
    integer chk_cnt  = 0;
    integer i, wd, n_send;

    task run_case(input integer id, input integer expect_ok,
                  input integer trunc_to, input integer user_bad);
        begin
            @(negedge clk);                       // 只在下降沿改驱动
            sidx     = 16'd0;
            slen     = (trunc_to > 0) ? trunc_to[15:0] : flen[15:0];
            stuser   = (user_bad != 0);
            ocnt     = 16'd0;
            o_done   = 1'b0;
            o_ok     = 1'b0;
            o_len    = 12'd0;
            o_total  = 16'd0;
            feeding  = 1'b1;

            for (wd = 0; wd < 40000 && !o_done; wd = wd + 1) @(negedge clk);

            @(negedge clk);
            feeding = 1'b0;
            stuser  = 1'b0;

            if (!o_done) begin
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] T%0d 超时：没有采到 m_tlast", id);
            end else begin
                // 全局硬约束：任何一帧吐出的字节数都不得超过一个槽（2 KiB），
                // 否则下游槽池会被写爆。这条对正例和负例都成立。
                chk_cnt = chk_cnt + 1;
                if (o_total > 2048) begin
                    fail_cnt = fail_cnt + 1;
                    $display("[FAIL] T%0d 输出 %0d 字节 > MAX_PAYLOAD 2048（会写爆槽）",
                             id, o_total);
                end
                chk_cnt = chk_cnt + 1;
                if (o_ok !== expect_ok[0:0]) begin
                    fail_cnt = fail_cnt + 1;
                    $display("[FAIL] T%0d ok 判定错: got=%b exp=%b (len=%0d total=%0d trunc=%0d filter=%0d)",
                             id, o_ok, expect_ok[0:0], o_len, o_total, drop_trunc, drop_filter);
                end
                if (expect_ok != 0) begin
                    chk_cnt = chk_cnt + 1;
                    if (o_len !== iplen[11:0]) begin
                        fail_cnt = fail_cnt + 1;
                        $display("[FAIL] T%0d m_len=%0d exp=%0d", id, o_len, iplen);
                    end
                    chk_cnt = chk_cnt + 1;
                    if (o_total !== iplen) begin
                        fail_cnt = fail_cnt + 1;
                        $display("[FAIL] T%0d 输出字节数=%0d exp=%0d", id, o_total, iplen);
                    end
                    for (i = 0; i < iplen; i = i + 1) begin
                        chk_cnt = chk_cnt + 1;
                        if (obuf[i] !== fbuf[14+i]) begin
                            fail_cnt = fail_cnt + 1;
                            if (fail_cnt <= 8)
                                $display("[FAIL] T%0d 字节[%0d] got=%02X exp=%02X",
                                         id, i, obuf[i], fbuf[14+i]);
                        end
                    end
                end
                $display("[INFO] T%0d ok=%b len=%0d total=%0d", id, o_ok, o_len, o_total);
            end
            repeat (6) @(negedge clk);
        end
    endtask

    initial begin
        $display("=== tb_prj14_p2_classify start ===");
        repeat (10) @(negedge clk);
        rst = 1'b0;
        repeat (4) @(negedge clk);

        build_udp_frame(1172, 5, 16'h0800, 8'd17, LOCAL_IP, 16'd47001, 0);
        run_case(1, 1, 0, 0);                    // P1 ip_len=1200

        build_udp_frame(0, 5, 16'h0800, 8'd17, LOCAL_IP, 16'd47001, 0);
        run_case(2, 1, 0, 0);                    // P2 ip_len=28

        build_udp_frame(100, 6, 16'h0800, 8'd17, LOCAL_IP, 16'd47001, 0);
        run_case(3, 1, 0, 0);                    // P3 IHL=6

        build_udp_frame(0, 5, 16'h0800, 8'd17, LOCAL_IP, 16'd47001, 18);
        run_case(4, 1, 0, 0);                    // P4 以太填充

        build_udp_frame(100, 5, 16'h86DD, 8'd17, LOCAL_IP, 16'd47001, 0);
        run_case(5, 0, 0, 0);                    // N1 ethertype

        build_udp_frame(100, 5, 16'h0800, 8'd17, LOCAL_IP, 16'd47999, 0);
        run_case(6, 0, 0, 0);                    // N2 端口

        build_udp_frame(100, 5, 16'h0800, 8'd17, 32'h0A0A000C, 16'd47001, 0);
        run_case(7, 0, 0, 0);                    // N3 目的 IP

        build_udp_frame(100, 5, 16'h0800, 8'd6,  LOCAL_IP, 16'd47001, 0);
        run_case(8, 0, 0, 0);                    // N4 协议

        build_udp_frame(100, 5, 16'h0800, 8'd17, LOCAL_IP, 16'd47001, 0);
        run_case(9, 0, flen - 10, 0);            // N5 截断

        build_udp_frame(100, 5, 16'h0800, 8'd17, LOCAL_IP, 16'd47001, 0);
        run_case(10, 0, 0, 1);                   // N6 上游坏帧

        build_udp_frame(2900, 5, 16'h0800, 8'd17, LOCAL_IP, 16'd47001, 0);
        run_case(11, 0, 0, 0);                   // N7 超长

        // N8 背靠背：两帧之间不停
        build_udp_frame(100, 5, 16'h0800, 8'd17, LOCAL_IP, 16'd47001, 0);
        run_case(12, 1, 0, 0);
        run_case(13, 1, 0, 0);

        $display("[INFO] keep=%0d drop=%0d trunc=%0d filter=%0d",
                 keep_frames, drop_frames, drop_trunc, drop_filter);
        $display("[INFO] total checks = %0d", chk_cnt);
        if (fail_cnt == 0) $display("TEST_PASS cases=13");
        else               $display("TEST_FAIL failures=%0d", fail_cnt);
        $finish;
    end

    initial begin
        #4000000;
        $display("TEST_FAIL watchdog at %0t", $time);
        $finish;
    end

endmodule
