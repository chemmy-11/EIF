// =============================================================================
// tb_prj14_dual.v — prj14 M1 双端离线回归（两端 = 同一个 prj14_endpoint）
// -----------------------------------------------------------------------------
// 结构
//   端点 A（角色 A）  GMII ← tb_gmii_traffic(A)     Aurora TX → tb_aurora_chan(A→B) → 端点 B 的 RX
//   端点 B（角色 B）  GMII ← tb_gmii_traffic(B)     Aurora TX → tb_aurora_chan(B→A) → 端点 A 的 RX
//   `tb_gmii_traffic` 打着真实 vendor `axis_gmii_rx/tx`（在 prj14_mac 里），
//   两端共用同一个 `prj14_endpoint` —— 所以仲裁、会话、信用、CDC 与顶层**是同一份 RTL**。
//
// 模式（xsim -testplusarg "MODE=<n> [FRAMES=<n>]"）
//   MODE=0  自检短例
//   MODE=1  饱和段（默认 100000 帧/方向）
//   MODE=2  损伤段：位翻转(CRC 错) → 光中断(信用归零) → 单侧断链重建
//
// 判据
//   P1 双向所有收到的帧逐字节正确（含前导/SFD/FCS/IP 头/UDP 端口）
//   P2 帧索引严格递增，无乱序/重复（丢帧在 MODE=2 才允许，且要能对上账）
//   P3 无入口丢槽、无接收 CRC/结构错、无会话错
//   P4 握手完成（两端 hs_done=1）
//   P5 信用不变量：任何一拍 `data_sent <= snap_credit`（发出去的 DATA 条数
//      永不超过对端累计授予的空槽数）
//   P6 MODE=2：信用确实归过零（门控真的合上过）、会话号在重建后变化
// =============================================================================
`timescale 1ns/1ps

// 注意：include 必须放在 module 内部（root scope 声明在 Verilog 2K 模式非法）

module tb_prj14_dual;

`include "tb_prj14_pat.vh"
// 用例参数（MODE / FRAMES）由运行脚本在 xvlog 之前写进 $work/tb_cfg.vh，
// 并通过 `-i $work` 带进来。缺这个 include 时下面的 `ifdef 永远不成立，
// 饱和段会悄悄跑成自检短例（实测踩过一次：m1 目录里跑出 mode=0 300 帧）。
`include "tb_cfg.vh"

    localparam [31:0] IP_A   = 32'h0A0A0001;   // 角色 A（PC1 侧，物理板 B）
    localparam [31:0] IP_B   = 32'h0A0A0002;   // 角色 B（PC2 侧，物理板 A）
    localparam [15:0] CFG_ID = 16'hA55A;       // 两端必须相同，否则 HELLO 互检不过

    reg clk_mac = 1'b0;  always #4.0 clk_mac = ~clk_mac;   // 125 MHz
    reg clk_aur = 1'b0;  always #3.2 clk_aur = ~clk_aur;   // 156.25 MHz
    reg rst = 1'b1;

    // ---------------- 端点 A ----------------
    wire [7:0] a_gmii_rxd, a_gmii_txd;
    wire       a_gmii_rx_dv, a_gmii_rx_er, a_gmii_tx_en, a_gmii_tx_er;
    wire [63:0] a_tx_tdata, a_rx_tdata;
    wire        a_tx_tlast, a_tx_tvalid, a_tx_tready, a_rx_tlast, a_rx_tvalid;
    wire [7:0]  a_tx_tkeep, a_rx_tkeep;
    reg         a_link = 1'b0;

    // ---------------- 端点 B ----------------
    wire [7:0] b_gmii_rxd, b_gmii_txd;
    wire       b_gmii_rx_dv, b_gmii_rx_er, b_gmii_tx_en, b_gmii_tx_er;
    wire [63:0] b_tx_tdata, b_rx_tdata;
    wire        b_tx_tlast, b_tx_tvalid, b_tx_tready, b_rx_tlast, b_rx_tvalid;
    wire [7:0]  b_tx_tkeep, b_rx_tkeep;
    reg         b_link = 1'b0;

    reg snap_command = 0;
    wire [479:0] snap_mac_a, snap_mac_b, stats_mac_a, stats_mac_b;
    wire [511:0] snap_aur_a, snap_aur_b, stats_aur_a, stats_aur_b;
    wire [31:0] mg_a, mg_b, ag_a, ag_b;
    wire ready_a, ready_b;
    reg [1:0] role_a = 2'b00, role_b = 2'b00;

    // ---------------- 端点实例（与顶层同一个模块）----------------
    prj14_endpoint #(
        .LOCAL_PORT(16'd47001), .CONFIG_ID(CFG_ID), .EPOCH(16'h0001)
    ) u_a_ep (
        .clk_mac(clk_mac), .rst_mac(rst), .clk_aur(clk_aur), .rst_aur(rst),
        .role_sel(role_a), .link_up(a_link),
        .gmii_rxd(a_gmii_rxd), .gmii_rx_dv(a_gmii_rx_dv), .gmii_rx_er(a_gmii_rx_er),
        .gmii_txd(a_gmii_txd), .gmii_tx_en(a_gmii_tx_en), .gmii_tx_er(a_gmii_tx_er),
        .au_tx_tdata(a_tx_tdata), .au_tx_tlast(a_tx_tlast),
        .au_tx_tkeep(a_tx_tkeep), .au_tx_tvalid(a_tx_tvalid), .au_tx_tready(a_tx_tready),
        .au_rx_tdata(a_rx_tdata), .au_rx_tlast(a_rx_tlast),
        .au_rx_tkeep(a_rx_tkeep), .au_rx_tvalid(a_rx_tvalid),
        .dbg_session(), .dbg_hs_done(), .dbg_credit(), .dbg_credit_left(),
        .dbg_data_sent(), .dbg_grant(), .dbg_credit_zero(),
        .dbg_in_pub(), .dbg_in_sent(), .dbg_out_pub(), .dbg_out_sent(),
        .dbg_drop_in_noslot(), .dbg_drop_in_bad(), .dbg_drop_in_len(),
        .dbg_drop_out_noslot(), .dbg_rx_err(), .dbg_sess_err(),
        .dbg_rebuild(), .dbg_out_free(), .dbg_tx_busy(),
        .stats_mac(stats_mac_a), .stats_aur(stats_aur_a)
    );

    prj14_endpoint #(
        .LOCAL_PORT(16'd47001), .CONFIG_ID(CFG_ID), .EPOCH(16'h0001)
    ) u_b_ep (
        .clk_mac(clk_mac), .rst_mac(rst), .clk_aur(clk_aur), .rst_aur(rst),
        .role_sel(role_b), .link_up(b_link),
        .gmii_rxd(b_gmii_rxd), .gmii_rx_dv(b_gmii_rx_dv), .gmii_rx_er(b_gmii_rx_er),
        .gmii_txd(b_gmii_txd), .gmii_tx_en(b_gmii_tx_en), .gmii_tx_er(b_gmii_tx_er),
        .au_tx_tdata(b_tx_tdata), .au_tx_tlast(b_tx_tlast),
        .au_tx_tkeep(b_tx_tkeep), .au_tx_tvalid(b_tx_tvalid), .au_tx_tready(b_tx_tready),
        .au_rx_tdata(b_rx_tdata), .au_rx_tlast(b_rx_tlast),
        .au_rx_tkeep(b_rx_tkeep), .au_rx_tvalid(b_rx_tvalid),
        .dbg_session(), .dbg_hs_done(), .dbg_credit(), .dbg_credit_left(),
        .dbg_data_sent(), .dbg_grant(), .dbg_credit_zero(),
        .dbg_in_pub(), .dbg_in_sent(), .dbg_out_pub(), .dbg_out_sent(),
        .dbg_drop_in_noslot(), .dbg_drop_in_bad(), .dbg_drop_in_len(),
        .dbg_drop_out_noslot(), .dbg_rx_err(), .dbg_sess_err(),
        .dbg_rebuild(), .dbg_out_free(), .dbg_tx_busy(),
        .stats_mac(stats_mac_b), .stats_aur(stats_aur_b)
    );

    prj14_snapshot u_a_snap(clk_mac, clk_aur, snap_command, stats_mac_a, stats_aur_a,
                             snap_mac_a, snap_aur_a, mg_a, ag_a, ready_a);
    prj14_snapshot u_b_snap(clk_mac, clk_aur, snap_command, stats_mac_b, stats_aur_b,
                             snap_mac_b, snap_aur_b, mg_b, ag_b, ready_b);

    task get_snapshot;
        begin
            @(negedge clk_aur);
            snap_command = !snap_command;
            repeat (20) @(negedge clk_aur);
            if (!(ready_a && ready_b && mg_a == ag_a && mg_b == ag_b && ag_a == ag_b))
                $fatal(1, "snapshot missing or cross-domain generations differ");
            $display("[INFO] snapshot gen=%0d GE good/admit/TX A=%0d/%0d/%0d B=%0d/%0d/%0d",
                     ag_a, snap_mac_a[0+:32], snap_mac_a[128+:32], snap_mac_a[320+:32],
                     snap_mac_b[0+:32], snap_mac_b[128+:32], snap_mac_b[320+:32]);
            $display("[INFO] snapshot optics TX/RX A=%0d/%0d B=%0d/%0d",
                     snap_aur_a[0+:32], snap_aur_a[32+:32], snap_aur_b[0+:32], snap_aur_b[32+:32]);
        end
    endtask

    // ---------------- Aurora 通道（A→B / B→A）----------------
    reg  [1:0] tm_a2b = 2'd0, tm_b2a = 2'd0;
    reg        fs_a2b = 1'b0, fs_b2a = 1'b0;
    reg        err_a2b = 1'b0;
    wire       ack_a2b;

    tb_aurora_chan u_chan_a2b (
        .clk(clk_aur), .rst(rst),
        .s_tdata(a_tx_tdata), .s_tlast(a_tx_tlast), .s_tkeep(a_tx_tkeep),
        .s_tvalid(a_tx_tvalid), .s_tready(a_tx_tready),
        .m_tdata(b_rx_tdata), .m_tlast(b_rx_tlast), .m_tkeep(b_rx_tkeep),
        .m_tvalid(b_rx_tvalid),
        .tmode(tm_a2b), .force_stall(fs_a2b), .err_req(err_a2b), .err_ack(ack_a2b),
        .seed(32'h1234_5678)
    );

    tb_aurora_chan u_chan_b2a (
        .clk(clk_aur), .rst(rst),
        .s_tdata(b_tx_tdata), .s_tlast(b_tx_tlast), .s_tkeep(b_tx_tkeep),
        .s_tvalid(b_tx_tvalid), .s_tready(b_tx_tready),
        .m_tdata(a_rx_tdata), .m_tlast(a_rx_tlast), .m_tkeep(a_rx_tkeep),
        .m_tvalid(a_rx_tvalid),
        .tmode(tm_b2a), .force_stall(fs_b2a), .err_req(1'b0), .err_ack(),
        .seed(32'h9E37_79B9)
    );

    // ---------------- GMII 业务模型 ----------------
    reg        run_a = 1'b0, run_b = 1'b0;
    reg        pause_a = 1'b0, pause_b = 1'b0;
    wire [31:0] a_inj, a_rx, a_err;
    wire [31:0] b_inj, b_rx, b_err;
    wire        a_gdone, b_gdone;
    // ---------------- 用例配置 ----------------
    // 用编译期宏而不是 xsim --testplusarg：本机 xsim 2023.1 对 --testplusarg 的
    // 解析很脆（值带空格会拆成位置参数；写两个也报 Too many positional options），
    // 而运行脚本本来就能在 xvlog 之前生成 tb_cfg.vh，宏更可靠。
`ifdef DUAL_MODE
    localparam integer MODE_N   = `DUAL_MODE;
`else
    localparam integer MODE_N   = 0;
`endif
`ifdef DUAL_FRAMES
    localparam integer FRAMES_N = `DUAL_FRAMES;
`else
    localparam integer FRAMES_N = 300;
`endif

    integer     mode;
    wire [31:0] nf_w = FRAMES_N[31:0];

    tb_gmii_traffic #(.LOCAL_IP(IP_A), .PEER_IP(IP_B), .TAG(0), .MODE(MODE_N)) u_traffic_a (
        .clk(clk_mac), .rst(rst), .run(run_a), .pause(pause_a), .n_frames(nf_w),
        .g_rxd(a_gmii_rxd), .g_rx_dv(a_gmii_rx_dv), .g_rx_er(a_gmii_rx_er),
        .g_txd(a_gmii_txd), .g_tx_en(a_gmii_tx_en), .g_tx_er(a_gmii_tx_er),
        .inj_cnt(a_inj), .rx_cnt(a_rx), .err_cnt(a_err), .gen_done(a_gdone)
    );

    tb_gmii_traffic #(.LOCAL_IP(IP_B), .PEER_IP(IP_A), .TAG(1), .MODE(MODE_N)) u_traffic_b (
        .clk(clk_mac), .rst(rst), .run(run_b), .pause(pause_b), .n_frames(nf_w),
        .g_rxd(b_gmii_rxd), .g_rx_dv(b_gmii_rx_dv), .g_rx_er(b_gmii_rx_er),
        .g_txd(b_gmii_txd), .g_tx_en(b_gmii_tx_en), .g_tx_er(b_gmii_tx_er),
        .inj_cnt(b_inj), .rx_cnt(b_rx), .err_cnt(b_err), .gen_done(b_gdone)
    );

    // ---------------- 信用不变量与门控观测 ----------------
    integer a_viol = 0, b_viol = 0;
    integer a_c0_cyc = 0, b_c0_cyc = 0;
    integer a_max_inflight = 0, b_max_inflight = 0;

    always @(posedge clk_aur) begin
        if (!rst) begin
            if (u_a_ep.dbg_hs_done) begin
                if (u_a_ep.dbg_data_sent > u_a_ep.dbg_credit) a_viol = a_viol + 1;
                if (u_a_ep.dbg_credit != 32'd0 && u_a_ep.dbg_credit_left == 32'd0)               a_c0_cyc = a_c0_cyc + 1;
                if ((u_a_ep.dbg_credit - u_a_ep.dbg_data_sent) > a_max_inflight)
                    a_max_inflight = u_a_ep.dbg_credit - u_a_ep.dbg_data_sent;
            end
            if (u_b_ep.dbg_hs_done) begin
                if (u_b_ep.dbg_data_sent > u_b_ep.dbg_credit) b_viol = b_viol + 1;
                if (u_b_ep.dbg_credit != 32'd0 && u_b_ep.dbg_credit_left == 32'd0)               b_c0_cyc = b_c0_cyc + 1;
                if ((u_b_ep.dbg_credit - u_b_ep.dbg_data_sent) > b_max_inflight)
                    b_max_inflight = u_b_ep.dbg_credit - u_b_ep.dbg_data_sent;
            end
        end
    end

    integer d_mac_a = 0, d_mac_b = 0;
    always @(posedge clk_mac) begin
        if (!rst) begin
            // 只数 tlast：分类器的 m_tlast 在带填充的短包上**不伴随 tvalid**
            // （m_ok/m_len 要等以太帧尾），所以 `tvalid && tlast` 会少算很多。
            if (u_a_ep.p2_tlast) d_mac_a = d_mac_a + 1;
            if (u_b_ep.p2_tlast) d_mac_b = d_mac_b + 1;
        end
    end

    // ---------------- 诊断（只在握手失败时看；限量打印）----------------
    integer d_ctl = 0, d_err = 0, d_pub = 0, d_tx = 0, d_rx = 0;
    always @(posedge clk_aur) begin
        if (!rst) begin
            // A 真正发到光链路上的前若干拍（看清 record_tx 到底吐了什么）
            if (u_a_ep.au_tx_tvalid && u_a_ep.au_tx_tready && d_tx < 20) begin
                $display("[DIAG] A tx word=%016X keep=%02X last=%b type=%02X len=%0d req_pend=%b t=%0t",
                         u_a_ep.au_tx_tdata, u_a_ep.au_tx_tkeep, u_a_ep.au_tx_tlast,
                         u_a_ep.req_type_q, u_a_ep.req_len_q, u_a_ep.tx_send_req, $time);
                d_tx = d_tx + 1;
            end
            if (u_b_ep.au_rx_tvalid && d_rx < 20) begin
                $display("[DIAG] B rx word=%016X keep=%02X last=%b t=%0t",
                         u_b_ep.au_rx_tdata, u_b_ep.au_rx_tkeep, u_b_ep.au_rx_tlast, $time);
                d_rx = d_rx + 1;
            end
            if (u_a_ep.u_record_rx.err_pulse && d_err < 20) begin
                $display("[DIAG] A rxerr code=%0d t=%0t", u_a_ep.u_record_rx.err_code, $time);
                d_err = d_err + 1;
            end
            if (u_b_ep.u_record_rx.err_pulse && d_err < 40) begin
                $display("[DIAG] B rxerr code=%0d t=%0t", u_b_ep.u_record_rx.err_code, $time);
                d_err = d_err + 1;
            end
            if (u_a_ep.u_ses.err_pulse && d_err < 12) begin
                $display("[DIAG] A ses_err code=%0d t=%0t", u_a_ep.u_ses.err_code, $time);
                d_err = d_err + 1;
            end
            if (u_b_ep.u_ses.err_pulse && d_err < 12) begin
                $display("[DIAG] B ses_err code=%0d t=%0t", u_b_ep.u_ses.err_code, $time);
                d_err = d_err + 1;
            end
            if (u_a_ep.u_slot_out.ctl_valid && d_ctl < 12) begin
                $display("[DIAG] A ctl word=%016X hs=%b t=%0t",
                         u_a_ep.u_slot_out.ctl_word, u_a_ep.u_ses.hs_done, $time);
                d_ctl = d_ctl + 1;
            end
            if (u_b_ep.u_slot_out.ctl_valid && d_ctl < 24) begin
                $display("[DIAG] B ctl word=%016X hs=%b t=%0t",
                         u_b_ep.u_slot_out.ctl_word, u_b_ep.u_ses.hs_done, $time);
                d_ctl = d_ctl + 1;
            end
            if (u_a_ep.u_record_rx.pub_valid && d_pub < 12) begin
                $display("[DIAG] A rxpub type=%02X len=%0d sess=%08X t=%0t",
                         u_a_ep.u_record_rx.pub_type, u_a_ep.u_record_rx.pub_len,
                         u_a_ep.u_record_rx.pub_session, $time);
                d_pub = d_pub + 1;
            end
            if (u_b_ep.u_record_rx.pub_valid && d_pub < 24) begin
                $display("[DIAG] B rxpub type=%02X len=%0d sess=%08X t=%0t",
                         u_b_ep.u_record_rx.pub_type, u_b_ep.u_record_rx.pub_len,
                         u_b_ep.u_record_rx.pub_session, $time);
                d_pub = d_pub + 1;
            end
        end
    end

    // ---------------- 用例配置打印 ----------------
    initial begin : cfg_blk
        mode = MODE_N;
        $display("[INFO] MODE=%0d FRAMES=%0d", mode, FRAMES_N);
    end

    // ---------------- 等待排空 ----------------
    // 判据不能用 DUT 的计数器：它们都是 **16 位饱和**计数器（到 0xFFFF 就不再进位），
    // 长跑超过 65535 帧后 `in_sent == in_pub` 恒成立，排空判定会立刻返回。
    // 实测代价（2026-12-04 MODE=1 首轮）：100k 帧只收到 99985，缺的 15 帧其实还挂在
    // 出口槽里没发出去 —— 是裁判自己失准，不是设计丢帧。
    // 这里改成看 **TB 侧 32 位帧计数**是否长时间不变（160 us 静默），与计数器宽度解耦。
    task wait_drain(input integer max_us);
        integer n, quiet;
        reg [31:0] pa, pb;
        begin
            n = 0; quiet = 0;
            pa = 32'hFFFFFFFF; pb = 32'hFFFFFFFF;
            while (n < max_us * 250) begin
                @(negedge clk_mac);
                n = n + 1;
                if (a_rx == pa && b_rx == pb) begin
                    quiet = quiet + 1;
                end else begin
                    quiet = 0;
                    pa = a_rx; pb = b_rx;
                end
                if (quiet > 20000) n = max_us * 250;   // 160 us 无新帧 ⇒ 排空
            end
            repeat (400) @(negedge clk_mac);
        end
    endtask

    // ---------------- 主流程 ----------------
    integer fails;
    integer exp_lost;     // MODE=2 里预期丢掉的帧数
    integer hw;
    reg [31:0] sess_a_0, sess_b_0, sess_a_1, sess_b_1;

    initial begin : main_blk
        fails = 0;
        exp_lost = 0;
        mode = MODE_N;

        repeat (20) @(negedge clk_mac);
        rst = 1'b0;
        repeat (20) @(negedge clk_mac);

        if (u_a_ep.dbg_role !== 3'b000 || u_b_ep.dbg_role !== 3'b000)
            $fatal(1, "role must be closed before explicit configuration");
        role_a = 2'b01; role_b = 2'b10;

        // 上链
        @(negedge clk_mac); a_link = 1'b1; b_link = 1'b1;
        // 等握手（最多 50 us）
        hw = 0;
        while ((!u_a_ep.dbg_hs_done || !u_b_ep.dbg_hs_done) && hw < 50*250) begin
            @(negedge clk_mac);
            hw = hw + 1;
        end
        if (!(u_a_ep.dbg_hs_done && u_b_ep.dbg_hs_done)) begin
            $display("[FAIL] P4 handshake a=%b b=%b", u_a_ep.dbg_hs_done, u_b_ep.dbg_hs_done);
            fails = fails + 1;
        end else begin
            $display("[INFO] handshake done session_a=%08X session_b=%08X",
                     u_a_ep.dbg_session, u_b_ep.dbg_session);
        end
        repeat (10) @(negedge clk_mac);
        sess_a_0 = u_a_ep.dbg_session;
        sess_b_0 = u_b_ep.dbg_session;

        if (mode == 1) begin
            tm_a2b = 2'd1; tm_b2a = 2'd1;       // 随机 TX ready 停顿
        end else if (mode == 2) begin
            tm_a2b = 2'd2; tm_b2a = 2'd2;       // 长突发停顿
        end

        run_a = 1'b1; run_b = 1'b1;

        if (mode == 2) begin
            // ---- 阶段 2：位翻转（CRC 错）----
            wait (a_inj >= 32'd300 && b_inj >= 32'd300);
            err_a2b = 1'b1;
            wait (ack_a2b == 1'b1);
            err_a2b = 1'b0;
            exp_lost = 1;
            $display("[INFO] bitflip injected, expect 1 lost frame A->B");
            wait (a_inj >= 32'd500 && b_inj >= 32'd500);

            // Block the last consumer with the optical link still running.
            // DATA must fill the advertised slots and then stop on zero credit.
            pause_a = 1'b1; pause_b = 1'b1;
            wait_drain(200);
            force u_a_ep.mac_tx_tvalid = 1'b0;
            force u_b_ep.mac_tx_tvalid = 1'b0;
            force u_a_ep.m_tready = 1'b0;
            force u_b_ep.m_tready = 1'b0;
            pause_a = 1'b0; pause_b = 1'b0;
            wait (a_inj >= 32'd720 && b_inj >= 32'd720);
            if (u_a_ep.dbg_credit_left != 0 || u_b_ep.dbg_credit_left != 0 ||
                a_c0_cyc == 0 || b_c0_cyc == 0)
                $fatal(1,"Real zero-credit stall was not reached");
            $display("[INFO] sustained zero credit A/B sent=%0d/%0d zero_cycles=%0d/%0d",
                u_a_ep.dbg_data_sent, u_b_ep.dbg_data_sent, a_c0_cyc, b_c0_cyc);
            release u_a_ep.mac_tx_tvalid;
            release u_b_ep.mac_tx_tvalid;
            release u_a_ep.m_tready;
            release u_b_ep.m_tready;
            wait (a_inj >= 32'd820 && b_inj >= 32'd820);

            // ---- 阶段 4：单侧断链 + 重建（只有 A 掉链）----
            pause_a = 1'b1; pause_b = 1'b1;
            wait_drain(200);
            // 让在途记录彻底走完再断链：否则断链瞬间的残余 DATA 会被 A 按
            // 契约 §7「未握手收到 DATA」记成一次 D8，判据就会把合法行为判成失败。
            repeat (2000) @(negedge clk_aur);
            @(negedge clk_mac); a_link = 1'b0;
            repeat (2000) @(negedge clk_aur);
            @(negedge clk_mac); a_link = 1'b1;
            repeat (4000) @(negedge clk_aur);
            sess_a_1 = u_a_ep.dbg_session;
            sess_b_1 = u_b_ep.dbg_session;
            $display("[INFO] rebuild: session_a %08X->%08X session_b %08X->%08X",
                     sess_a_0, sess_a_1, sess_b_0, sess_b_1);
            if (sess_a_1 == sess_a_0) begin
                $display("[FAIL] P6 session A did not change after rebuild"); fails = fails + 1;
            end
            if (sess_a_1 != sess_b_1) begin
                $display("[FAIL] P6 session mismatch after rebuild a=%08X b=%08X",
                         sess_a_1, sess_b_1); fails = fails + 1;
            end
            if (!(u_a_ep.dbg_hs_done && u_b_ep.dbg_hs_done)) begin
                $display("[FAIL] P6 handshake lost after rebuild"); fails = fails + 1;
            end
            pause_a = 1'b0; pause_b = 1'b0;
        end

        if (mode == 1) begin
            wait (a_inj >= nf_w/2 && b_inj >= nf_w/2);
            get_snapshot;
        end
        wait (a_gdone && b_gdone);
        wait_drain(500);
        if (mode == 6) begin
            // Apply the opposite roles without resetting either device or link.
            role_a = 2'b10;
            role_b = 2'b01;
            repeat (5000) @(negedge clk_mac);
            if (!u_a_ep.dbg_hs_done || !u_b_ep.dbg_hs_done ||
                u_a_ep.dbg_session == sess_a_0 || u_a_ep.dbg_session != u_b_ep.dbg_session ||
                u_a_ep.board_mac !== 48'h020000000B01 || u_b_ep.board_mac !== 48'h020000000A01 ||
                u_a_ep.peer_ip !== IP_A || u_b_ep.peer_ip !== IP_B ||
                u_a_ep.host_mac !== 48'hA82BDD76DFA2 || u_b_ep.host_mac !== 48'h083C03A02696 ||
                u_a_ep.sin_free_cnt != 32 || u_b_ep.sin_free_cnt != 32)
                $fatal(1,"Role reconfiguration did not atomically rebuild both endpoints");
            $display("[INFO] live role swap: session %08x -> %08x",
                sess_a_0,u_a_ep.dbg_session);
        end
        get_snapshot;
        if (mode != 2 && (snap_mac_a[128+:32] != nf_w || snap_mac_b[128+:32] != nf_w ||
            snap_mac_a[320+:32] != nf_w || snap_mac_b[320+:32] != nf_w ||
            snap_aur_a[0+:32] != nf_w || snap_aur_a[32+:32] != nf_w ||
            snap_aur_b[0+:32] != nf_w || snap_aur_b[32+:32] != nf_w ||
            snap_mac_a[384+:64] != u_traffic_a.received_ip_bytes ||
            snap_mac_b[384+:64] != u_traffic_b.received_ip_bytes ||
            snap_aur_a[128+:64] != u_traffic_a.received_ip_bytes ||
            snap_aur_b[128+:64] != u_traffic_b.received_ip_bytes))
            $fatal(1, "snapshot disagrees with the wire scoreboard");

        if (mode == 3) begin
            $display("[INFO] mode3 A rx Mbps=%f B rx Mbps=%f timestamps ps A=%0t/%0t B=%0t/%0t",
                (a_rx-1)*9600.0*1000.0/(u_traffic_a.last_tx-u_traffic_a.first_tx-1254*8),
                (b_rx-1)*9600.0*1000.0/(u_traffic_b.last_tx-u_traffic_b.first_tx-1254*8),
                u_traffic_a.first_tx, u_traffic_a.last_tx, u_traffic_b.first_tx, u_traffic_b.last_tx);
            $display("[INFO] queue min free A(in/out)=%0d/%0d B=%0d/%0d",
                snap_mac_a[448+:6], snap_aur_a[390+:6], snap_mac_b[448+:6], snap_aur_b[390+:6]);
        end

        // ---------------- 汇总 ----------------
        $display("[INFO] A->B inj=%0d rx=%0d errs=%0d | B->A inj=%0d rx=%0d errs=%0d",
                 a_inj, b_rx, b_err, b_inj, a_rx, a_err);
        $display("[INFO] epA: in_pub=%0d in_sent=%0d out_pub=%0d out_sent=%0d drop(ns/bad/len)=%0d/%0d/%0d out_ns=%0d rxerr=%0d sesserr=%0d rebuild=%0d",
                 u_a_ep.dbg_in_pub, u_a_ep.dbg_in_sent, u_a_ep.dbg_out_pub, u_a_ep.dbg_out_sent,
                 u_a_ep.dbg_drop_in_noslot, u_a_ep.dbg_drop_in_bad, u_a_ep.dbg_drop_in_len,
                 u_a_ep.dbg_drop_out_noslot,
                 u_a_ep.dbg_rx_err, u_a_ep.dbg_sess_err, u_a_ep.dbg_rebuild);
        $display("[INFO] epB: in_pub=%0d in_sent=%0d out_pub=%0d out_sent=%0d drop(ns/bad/len)=%0d/%0d/%0d out_ns=%0d rxerr=%0d sesserr=%0d rebuild=%0d",
                 u_b_ep.dbg_in_pub, u_b_ep.dbg_in_sent, u_b_ep.dbg_out_pub, u_b_ep.dbg_out_sent,
                 u_b_ep.dbg_drop_in_noslot, u_b_ep.dbg_drop_in_bad, u_b_ep.dbg_drop_in_len,
                 u_b_ep.dbg_drop_out_noslot,
                 u_b_ep.dbg_rx_err, u_b_ep.dbg_sess_err, u_b_ep.dbg_rebuild);
        $display("[INFO] credit: violA=%0d violB=%0d credit0_cyc A=%0d B=%0d maxinflight A=%0d B=%0d",
                 a_viol, b_viol, a_c0_cyc, b_c0_cyc, a_max_inflight, b_max_inflight);
        $display("[INFO] p2A: mac_frames=%0d keep=%0d drop=%0d trunc=%0d filter=%0d badfcs=%0d badframe=%0d",
                 d_mac_a, u_a_ep.u_p2.keep_frames, u_a_ep.u_p2.drop_frames,
                 u_a_ep.u_p2.drop_trunc, u_a_ep.u_p2.drop_filter,
                 u_a_ep.u_mac.u_rx.error_bad_fcs, u_a_ep.u_mac.u_rx.error_bad_frame);
        $display("[INFO] p2B: mac_frames=%0d keep=%0d drop=%0d trunc=%0d filter=%0d badfcs=%0d badframe=%0d",
                 d_mac_b, u_b_ep.u_p2.keep_frames, u_b_ep.u_p2.drop_frames,
                 u_b_ep.u_p2.drop_trunc, u_b_ep.u_p2.drop_filter,
                 u_b_ep.u_mac.u_rx.error_bad_fcs, u_b_ep.u_mac.u_rx.error_bad_frame);
        $display("[INFO] A->B rcvd frames=%0d expected=%0d | B->A rcvd frames=%0d expected=%0d",
                 b_rx, a_inj - exp_lost, a_rx, b_inj);

        // ---------------- 判据 ----------------
        if (a_err != 0) begin
            $display("[FAIL] P1 content errors on A side: %0d", a_err); fails = fails + 1;
        end
        if (b_err != 0) begin
            $display("[FAIL] P1 content errors on B side: %0d", b_err); fails = fails + 1;
        end
        if (a_inj != nf_w) begin
            $display("[FAIL] A injected %0d != %0d", a_inj, nf_w); fails = fails + 1;
        end
        if (b_inj != nf_w) begin
            $display("[FAIL] B injected %0d != %0d", b_inj, nf_w); fails = fails + 1;
        end
        if (a_viol != 0 || b_viol != 0) begin
            $display("[FAIL] P5 credit invariant violated A=%0d B=%0d", a_viol, b_viol);
            fails = fails + 1;
        end
        // MODE=2 里 record_rx 的错误脉冲可能包含 E_CRC（注入的位翻转）与
        // E_NOSLOT（长断光恢复瞬间的突发），所以这里只要求「至少发生过」，
        // 具体错误码由上面的 [DIAG] rxerr code= 行给证。
        if (u_a_ep.dbg_rx_err != 0 || (mode == 2 ? (u_b_ep.dbg_rx_err < 1)
                                                : (u_b_ep.dbg_rx_err != 0))) begin
            $display("[FAIL] P3 rx_err A=%0d B=%0d (mode=%0d)",
                     u_a_ep.dbg_rx_err, u_b_ep.dbg_rx_err, mode);
            fails = fails + 1;
        end
        // 单侧重建期间，对端可能正好有残留在途的 DATA/HELLO，按契约 §7 记一次 D8
        // 或 E_HELLO_* 属**合法**计数（不是缺陷），所以 MODE=2 只报不判。
        if (mode != 2 && (u_a_ep.dbg_sess_err != 0 || u_b_ep.dbg_sess_err != 0)) begin
            $display("[FAIL] P3 session errors A=%0d B=%0d",
                     u_a_ep.dbg_sess_err, u_b_ep.dbg_sess_err); fails = fails + 1;
        end
        if (mode == 2) begin
            $display("[INFO] P3/session during single-sided rebuild: A=%0d B=%0d (contract-allowed)",
                     u_a_ep.dbg_sess_err, u_b_ep.dbg_sess_err);
        end
        if (!(u_a_ep.dbg_hs_done && u_b_ep.dbg_hs_done)) begin
            $display("[FAIL] P4 handshake not up at end"); fails = fails + 1;
        end
        if (mode == 2 && a_c0_cyc == 0 && b_c0_cyc == 0) begin
            $display("[FAIL] P6 credit never reached zero (gate not exercised)");
            fails = fails + 1;
        end
        // 到账核对：收到的帧 + 已知丢失 + 入口丢槽 = 注入帧数
        if (mode != 2) begin
            if (b_rx != a_inj - exp_lost) begin
                $display("[FAIL] P2 A->B delivered %0d expected %0d", b_rx, a_inj - exp_lost);
                fails = fails + 1;
            end
            if (a_rx != b_inj) begin
                $display("[FAIL] P2 B->A delivered %0d expected %0d", a_rx, b_inj);
                fails = fails + 1;
            end
            if (mode != 5 && (u_a_ep.dbg_drop_in_noslot + u_a_ep.dbg_drop_in_bad + u_a_ep.dbg_drop_in_len +
                u_b_ep.dbg_drop_in_noslot + u_b_ep.dbg_drop_in_bad + u_b_ep.dbg_drop_in_len != 0)) begin
                $display("[FAIL] P3 ingress drops in lossless mode"); fails = fails + 1;
            end
        end

        if (mode == 2 && (b_rx + snap_mac_a[224+:32] + exp_lost != a_inj ||
            a_rx + snap_mac_b[224+:32] != b_inj || snap_aur_b[192+:32] != exp_lost ||
            snap_aur_a[192+:32] != 0))
            $fatal(1,"Impairment losses do not reconcile with CRC and ingress slot counters");

        if (mode == 5 && (snap_mac_a[256+:32] != 3 || snap_mac_b[256+:32] != 3 ||
                          u_a_ep.u_p2.drop_filter != 3 || u_b_ep.u_p2.drop_filter != 3))
            $fatal(1, "negative MAC/IP/version stimuli must be attributed to P2 filters");

        if (fails == 0)
            $display("TEST_PASS mode=%0d frames_per_dir=%0d", mode, nf_w);
        else
            $display("TEST_FAIL mode=%0d fails=%0d", mode, fails);
        $finish;
    end

    // ---------------- 超时守护 ----------------
    // 注意：#3000000000 会溢出 32 位有符号整数（xvlog 报 VRFC 10-9277），
    // 被当成 0 后看门狗会在 0 时刻立刻触发，把正常仿真判成超时。
    initial begin : wd_blk
        #2000000000;                  // 2 s 仿真时间（饱和段实测约 0.3 s）
        $display("[FAIL] watchdog: injA=%0d rxB=%0d injB=%0d rxA=%0d", a_inj, b_rx, b_inj, a_rx);
        $display("TEST_FAIL watchdog");
        $finish;
    end

endmodule
