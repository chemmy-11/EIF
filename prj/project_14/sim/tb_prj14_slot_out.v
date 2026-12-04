// =============================================================================
// tb_prj14_slot_out.v — 出口槽通道自检（2026-12-04）
// -----------------------------------------------------------------------------
// 模拟 record_rx 的行为：按字写（w_addr/w_data/w_we），写完给 pub_valid。
//   · pub_push=1 → DATA，应由字节读侧按序吐出
//   · pub_push=0 → 控制记录，槽就地回收，负载由 ctl_word/ctl_valid 交给会话模块
//
// 判据
//   O1  DATA 字节流逐字节正确、len/seq 正确
//   O2  控制记录的 ctl_word 等于其首字负载、ctl_valid 恰好出现一次、**不进以太流**
//   O3  预保留槽方案：idle 时 free_cnt 恒为 31（32 个里 1 个被预留）
//   O4  全部读完后无槽泄漏：free_cnt + 预留 = 32
//   O5  cnt_pub / cnt_ctl / cnt_sent 计数正确
//
// 驱动纪律：全部在 negedge 驱动，采样也在 negedge。
// =============================================================================
`timescale 1ns/1ps

module tb_prj14_slot_out;

    localparam integer MAXLEN = 2048;

    reg wr_clk = 1'b0;
    always #3.2 wr_clk = ~wr_clk;               // 156.25 MHz（Aurora）
    reg rd_clk = 1'b0;
    always #4.0 rd_clk = ~rd_clk;               // 125 MHz（以太）

    reg rst_wr = 1'b1;
    reg rst_rd = 1'b1;

    reg  [7:0]  w_addr;
    reg  [63:0] w_data;
    reg         w_we;
    reg         pub_valid, pub_push;
    reg  [11:0] pub_len;
    reg  [31:0] pub_seq;
    reg  [15:0] pub_epoch = 16'h0055;
    wire        slot_avail;
    wire [4:0]  rx_slot;
    wire [63:0] ctl_word;
    wire        ctl_valid;
    wire [15:0] cnt_pub, cnt_ctl, cnt_drop_noslot;
    wire [5:0]  free_cnt;

    wire        m_tvalid;
    wire [7:0]  m_tdata;
    wire        m_tlast;
    reg         ready_tb;
    reg         use_mac = 1'b0;
    wire        mac_ready;
    wire        m_tready = use_mac ? mac_ready : ready_tb;
    wire [7:0]  gmii_d, mac_d;
    wire        gmii_en, gmii_er, mac_valid, mac_last, mac_bad;
    wire        bad_frame, bad_fcs, underflow;

    prj14_mac u_mac_loop (
        .clk(rd_clk), .rst(rst_rd),
        .gmii_rxd(gmii_d), .gmii_rx_dv(gmii_en), .gmii_rx_er(gmii_er),
        .gmii_txd(gmii_d), .gmii_tx_en(gmii_en), .gmii_tx_er(gmii_er),
        .rx_tdata(mac_d), .rx_tvalid(mac_valid), .rx_tlast(mac_last), .rx_tuser(mac_bad),
        .tx_tdata(m_tdata), .tx_tvalid(use_mac && m_tvalid), .tx_tready(mac_ready),
        .tx_tlast(m_tlast), .tx_tuser(1'b0), .cfg_rx_enable(1'b1), .cfg_tx_enable(1'b1),
        .rx_start_packet(), .rx_error_bad_frame(bad_frame), .rx_error_bad_fcs(bad_fcs),
        .tx_start_packet(), .tx_error_underflow(underflow)
    );
    wire [11:0] m_len;
    wire [31:0] m_seq;
    wire [15:0] cnt_sent;

    prj14_slot_out #(
        .SLOT_NUM(32), .SLOT_IDX_W(5), .WORD_ADDR_W(8), .MAXLEN(MAXLEN)
    ) u_dut (
        .clk_wr(wr_clk), .rst_wr(rst_wr),
        .w_addr(w_addr), .w_data(w_data), .w_we(w_we),
        .pub_valid(pub_valid), .pub_len(pub_len), .pub_seq(pub_seq),
        .pub_epoch(pub_epoch), .pub_push(pub_push),
        .slot_avail(slot_avail), .rx_slot(rx_slot),
        .ctl_word(ctl_word), .ctl_valid(ctl_valid),
        .cnt_pub(cnt_pub), .cnt_ctl(cnt_ctl), .cnt_drop_noslot(cnt_drop_noslot),
        .free_cnt(free_cnt),
        .clk_rd(rd_clk), .rst_rd(rst_rd),
        .m_tvalid(m_tvalid), .m_tdata(m_tdata), .m_tlast(m_tlast),
        .m_tready(m_tready), .m_len(m_len), .m_seq(m_seq), .cnt_sent(cnt_sent)
    );

    localparam integer NP = 32;
    integer p_id  [0:NP-1];
    integer p_len [0:NP-1];
    integer n_data = 0;

    function [7:0] pat(input integer id, input integer i);
        begin
            pat = (id * 53 + i * 7 + 8'hC3) & 8'hFF;
        end
    endfunction

    function [63:0] word_of(input integer id, input integer len, input integer w);
        integer j;
        reg [63:0] v;
        begin
            v = 64'd0;
            for (j = 0; j < 8; j = j + 1)
                if ((w*8 + j) < len)
                    v = v | ({56'd0, pat(id, w*8 + j)} << (j*8));
            word_of = v;
        end
    endfunction

    integer rseed = 32'h1357;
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

    // 模拟 record_rx 写一条 DATA 记录
    task wr_data(input integer id, input integer len);
        integer nw, w;
        begin
            nw = (len + 7) / 8;
            wd = 0;
            while (!slot_avail && wd < 1000) begin @(negedge wr_clk); wd = wd + 1; end
            chk_cnt = chk_cnt + 1;
            if (!slot_avail) begin fail_cnt = fail_cnt + 1; $display("[FAIL] 等不到 slot_avail"); end
            for (w = 0; w < nw; w = w + 1) begin
                @(negedge wr_clk);
                w_addr = w[7:0];
                w_data = word_of(id, len, w);
                w_we   = 1'b1;
            end
            @(negedge wr_clk);
            w_we      = 1'b0;
            pub_valid = 1'b1;
            pub_push  = 1'b1;
            pub_len   = len[11:0];
            pub_seq   = n_data[31:0];
            @(negedge wr_clk);
            pub_valid = 1'b0;
            repeat (3) @(negedge wr_clk);
            p_id [n_data] = id;
            p_len[n_data] = len;
            n_data = n_data + 1;
        end
    endtask

    // 模拟 record_rx 写一条控制记录（单字负载）
    task wr_ctl(input [63:0] payload);
        begin
            wd = 0;
            while (!slot_avail && wd < 1000) begin @(negedge wr_clk); wd = wd + 1; end
            @(negedge wr_clk);
            w_addr = 8'd0;
            w_data = payload;
            w_we   = 1'b1;
            @(negedge wr_clk);
            w_we      = 1'b0;
            pub_valid = 1'b1;
            pub_push  = 1'b0;
            pub_len   = 12'd8;
            pub_seq   = 32'd0;
            @(negedge wr_clk);
            pub_valid = 1'b0;
            repeat (3) @(negedge wr_clk);
        end
    endtask

    // 读一帧并比对
    task rd_frame(input integer k, input integer random_ready);
        integer idx, got_last, bytes;
        begin
            idx = 0; wd = 0; got_last = 0; bytes = 0;
            while (wd < 200000) begin
                @(negedge rd_clk);
                ready_tb = (random_ready == 0) ? 1'b1 : (($random(rseed) & 3) != 0);
                if (ready_tb && m_tvalid) begin
                    chk_cnt = chk_cnt + 1;
                    if (m_tdata !== pat(p_id[k], idx)) begin
                        fail_cnt = fail_cnt + 1;
                        if (fail_cnt <= 8)
                            $display("[FAIL] O1 帧%0d 字节%0d got=%02X exp=%02X",
                                     k, idx, m_tdata, pat(p_id[k], idx));
                    end
                    chk_cnt = chk_cnt + 1;
                    if (m_len !== p_len[k][11:0]) begin
                        fail_cnt = fail_cnt + 1;
                        if (fail_cnt <= 8) $display("[FAIL] O1 m_len=%0d exp=%0d", m_len, p_len[k]);
                    end
                    chk_cnt = chk_cnt + 1;
                    if (m_seq !== k[31:0]) begin
                        fail_cnt = fail_cnt + 1;
                        if (fail_cnt <= 8) $display("[FAIL] O1 m_seq=%0d exp=%0d", m_seq, k);
                    end
                    bytes = bytes + 1;
                    if (m_tlast) begin got_last = 1; wd = 200000; end
                    else idx = idx + 1;
                end
                wd = wd + 1;
            end
            @(negedge rd_clk);
            ready_tb = 1'b0;
            chk_cnt = chk_cnt + 1;
            if (!got_last) begin
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] O1 帧%0d 超时：%0d 字节未见 tlast", k, bytes);
            end
            chk_cnt = chk_cnt + 1;
            if (bytes != p_len[k]) begin
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] O1 帧%0d 字节数=%0d exp=%0d", k, bytes, p_len[k]);
            end
        end
    endtask

    task mac_frame(input integer k);
        integer b, clocks;
        reg ended;
        begin
            b = 0; clocks = 0; ended = 0;
            @(negedge rd_clk); use_mac = 1;
            while (!ended && clocks < 4096) begin
                @(negedge rd_clk);
                if (underflow || bad_frame || bad_fcs)
                    $fatal(1, "TEST_FAIL GMII seq=%0d underflow=%b bad_frame=%b bad_fcs=%b", k, underflow, bad_frame, bad_fcs);
                if (mac_valid) begin
                    chk_cnt = chk_cnt + 1;
                    if (mac_bad || mac_d !== pat(p_id[k], b) || mac_last !== (b == p_len[k]-1))
                        $fatal(1, "TEST_FAIL GMII seq=%0d byte=%0d got=%h expected=%h", k, b, mac_d, pat(p_id[k], b));
                    b = b + 1;
                    ended = mac_last;
                end
                clocks = clocks + 1;
            end
            use_mac = 0;
            if (!ended || b != p_len[k]) $fatal(1, "TEST_FAIL GMII watchdog bytes=%0d", b);
            $display("[PASS] slot_to_gmii len=%0d bytes=%0d FCS_OK", p_len[k], b);
        end
    endtask

    task idle_wr(input integer n);
        integer x;
        begin
            for (x = 0; x < n; x = x + 1) @(negedge wr_clk);
        end
    endtask

    // 控制记录监视
    integer ctl_seen = 0;
    reg [63:0] ctl_last;
    always @(posedge wr_clk) begin
        if (ctl_valid) begin ctl_seen <= ctl_seen + 1; ctl_last <= ctl_word; end
    end

    reg [63:0] helloa = 64'h1111_2222_3333_4444;
    reg [63:0] hellob = 64'hAAAA_BBBB_CCCC_DDDD;

    initial begin
        $display("=== tb_prj14_slot_out start ===");
        w_we = 0; w_addr = 0; w_data = 0;
        pub_valid = 0; pub_push = 0; pub_len = 0; pub_seq = 0;
        ready_tb = 0;
        repeat (8) @(negedge wr_clk);
        rst_wr = 1'b0; rst_rd = 1'b0;
        repeat (6) @(negedge wr_clk);

        chk("O3 idle free_cnt", free_cnt, 31);
        chk("O3 slot_avail", slot_avail, 1);

        // ---- 数据帧 ----
        wr_data(1, 40);
        wr_data(2, 100);
        wr_data(3, 33);
        idle_wr(20);
        chk("O5 cnt_pub", cnt_pub, 3);

        for (i = 0; i < 3; i = i + 1) rd_frame(i, 1);
        idle_wr(40);
        chk("O5 cnt_sent", cnt_sent, 3);

        // ---- 控制记录 ----
        ctl_seen = 0;
        wr_ctl(helloa);
        idle_wr(10);
        chk("O2 ctl_seen", ctl_seen, 1);
        chk_cnt = chk_cnt + 1;
        if (ctl_last !== helloa) begin
            fail_cnt = fail_cnt + 1;
            $display("[FAIL] O2 ctl_word=%016X exp=%016X", ctl_last, helloa);
        end
        wr_ctl(hellob);
        idle_wr(10);
        chk("O2 ctl_seen2", ctl_seen, 2);
        chk_cnt = chk_cnt + 1;
        if (ctl_last !== hellob) begin
            fail_cnt = fail_cnt + 1;
            $display("[FAIL] O2 ctl_word2=%016X exp=%016X", ctl_last, hellob);
        end
        chk("O5 cnt_ctl", cnt_ctl, 2);
        chk("O2 控制记录不进以太流", cnt_sent, 3);

        wr_data(4, 64);
        wr_data(5, 1472);
        wr_data(6, 2048);
        mac_frame(3);
        mac_frame(4);
        mac_frame(5);

        // ---- O4 无槽泄漏 ----
        idle_wr(40);
        chk("O4 最终 free_cnt", free_cnt, 31);
        chk("O4 无丢槽", cnt_drop_noslot, 0);

        $display("[INFO] final pub=%0d ctl=%0d sent=%0d free=%0d noslot=%0d",
                 cnt_pub, cnt_ctl, cnt_sent, free_cnt, cnt_drop_noslot);
        $display("[INFO] total checks = %0d", chk_cnt);
        if (fail_cnt == 0) $display("TEST_PASS cases=8");
        else               $display("TEST_FAIL failures=%0d", fail_cnt);
        $finish;
    end

    initial begin
        #10000000;
        $display("[FAIL] watchdog pub=%0d ctl=%0d sent=%0d", cnt_pub, cnt_ctl, cnt_sent);
        $display("TEST_FAIL watchdog");
        $finish;
    end

endmodule
