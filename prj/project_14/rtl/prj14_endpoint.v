// =============================================================================
// prj14_endpoint.v — 单端完整数据面（顶层与双端仿真共用同一个实例）
// -----------------------------------------------------------------------------
// 为什么要把顶层的数据路径抽出来：
//   M1 的验收要求双端仿真「走与顶层一致的仲裁和会话路径」。如果 TB 里重画一遍
//   仲裁器，那么 TB 通过只能证明 TB 自己，证明不了顶层。所以把
//   入口槽 → 仲裁 → record_tx → 会话 → record_rx → 出口槽 整块放在这里，
//   `prj14_top` 与 `sim/tb_prj14_dual.v` **各实例化同一个模块**，结构上保证一致。
//
// 本模块负责的三件事（都是 M1 收口项，改动前先读理由）
//   1) 远端信用门控 DATA
//      契约 `docs/contracts/prj14_internal_record_v1.md` §2 规定 CREDIT.seq 是
//      **累计**空槽数。本端累计授予 = 握手瞬间的空槽数 + 此后每回收一个槽 +1
//      （见 prj14_slot_out 的 cnt_grant / grant_base）。
//      发送侧维护 data_sent_cnt，只有当 `snap_credit > data_sent_cnt` 才允许
//      起一条新 DATA —— 信用归零即停发。旧版 `data_ready = desc_avail && hs_done`
//      完全没有信用项，且会话模块发的是**电平**而不是累计值，两处一起错。
//   2) frames_done 的跨域
//      `prj14_slot_out.cnt_sent` 在 clk_mac（该模块 clk_rd = clk_mac）上计数，
//      而会话模块整体在 clk_aur。16 位二进制计数器直接 2FF 同步会因各位偏斜
//      采到中间值，故改用「toggle 跨域 + 目标域重新计数」：源域每增加一帧翻转
//      一次单比特，目标域 2FF 后异或取边沿。125 MHz 下相邻两帧至少隔 608 ns，
//      远大于 clk_aur 的 6.4 ns 周期，toggle 不会被漏采。
//      （`sin_cnt_sent` **不是**跨域：prj14_slot_in 的 clk_rd 就是 clk_aur。）
//   3) 会话重建
//      本模块把 `hs_done` 的上升沿作为信用基线重装点，断链后 `!hs_done` 期间
//      累计授予与已发计数都清零，重建后两端从同一个零点重新对齐。
// =============================================================================
`default_nettype none

`include "prj14_pkg.vh"

module prj14_endpoint #(
    parameter [15:0] LOCAL_PORT = `P14_UDP_PORT,
    parameter [15:0] CONFIG_ID  = `P14_A_CONFIG_ID,
    parameter [15:0] EPOCH      = 16'h0001
) (
    // ---- 时钟与复位（两个真实并发域）----
    input  wire        clk_mac,                 // 125 MHz
    input  wire        rst_mac,
    input  wire        clk_aur,                 // Aurora user_clk
    input  wire        rst_aur,

    // ---- 配置 ----
    input  wire [1:0]  role_sel,                // 00/11 closed, 01 A, 10 B
    input  wire        link_up,                 // 光链路 up（clk_aur 域）

    // ---- GMII 字节口（与 rgmii_if 的 gmii_* 直连；TB 直接驱动）----
    input  wire [7:0]  gmii_rxd,
    input  wire        gmii_rx_dv,
    input  wire        gmii_rx_er,
    output wire [7:0]  gmii_txd,
    output wire        gmii_tx_en,
    output wire        gmii_tx_er,

    // ---- Aurora TX（record_tx 输出）----
    output wire [63:0] au_tx_tdata,
    output wire        au_tx_tlast,
    output wire [7:0]  au_tx_tkeep,
    output wire        au_tx_tvalid,
    input  wire        au_tx_tready,

    // ---- Aurora RX（record_rx 输入；真链路无反压，故没有 ready）----
    input  wire [63:0] au_rx_tdata,
    input  wire        au_rx_tlast,
    input  wire [7:0]  au_rx_tkeep,
    input  wire        au_rx_tvalid,

    // ---- 观测（顶层接 VIO，TB 接计分板）----
    output wire [2:0]  dbg_role,
    output wire [31:0] dbg_session,
    output wire        dbg_hs_done,
    output wire [31:0] dbg_credit,              // 对端累计授予（snap_credit）
    output wire [31:0] dbg_credit_left,         // snap_credit - data_sent_cnt
    output wire [31:0] dbg_data_sent,           // 本端已起发的 DATA 条数（握手后清零）
    output wire [31:0] dbg_grant,               // 本端累计授予给对端的空槽数
    output wire        dbg_credit_zero,         // 信用为 0（停发状态）
    output wire [15:0] dbg_in_pub,
    output wire [15:0] dbg_in_sent,
    output wire [15:0] dbg_out_pub,
    output wire [15:0] dbg_out_sent,
    output wire [15:0] dbg_drop_in_noslot,
    output wire [15:0] dbg_drop_in_bad,
    output wire [15:0] dbg_drop_in_len,
    output wire [15:0] dbg_drop_out_noslot,
    output wire [15:0] dbg_rx_err,
    output wire [15:0] dbg_sess_err,
    output wire [15:0] dbg_rebuild,
    output wire [5:0]  dbg_out_free,
    output wire        dbg_tx_busy,
    output wire [1:0]  dbg_rx_mac_errors,
    output wire [479:0] stats_mac,
    output wire [511:0] stats_aur
);

    // =========================================================================
    // MAC + P2 分类（clk_mac 域）
    // =========================================================================
    wire aur_enabled, role, mac_enabled, mac_role, accept_new_tx;
    wire optical_idle, mac_drained;
    prj14_role u_role (
        .clk_aur(clk_aur), .rst_aur(rst_aur),
        .clk_mac(clk_mac), .rst_mac(rst_mac),
        .select_role(role_sel), .optical_idle(optical_idle), .mac_drained(mac_drained),
        .aur_enabled(aur_enabled), .aur_role(role),
        .mac_enabled(mac_enabled), .mac_role(mac_role),
        .accept_new_tx(accept_new_tx)
    );
    wire rst_mac_dp = rst_mac || !mac_enabled;
    wire rst_aur_dp = rst_aur || !aur_enabled;

    wire [47:0] board_mac = mac_role ? 48'h020000000B01 : 48'h020000000A01;
    wire [47:0] host_mac  = mac_role ? 48'hA82BDD76DFA2 : 48'h083C03A02696;
    wire [31:0] peer_ip   = mac_role ? 32'h0A0A0001 : 32'h0A0A0002;
    wire hs_done;
    reg allow_host_aur = 1'b0;
    (* ASYNC_REG = "TRUE" *) reg [1:0] host_enable_mac = 2'b00;
    always @(posedge clk_aur)
        allow_host_aur <= !rst_aur_dp && hs_done && accept_new_tx;
    always @(posedge clk_mac)
        host_enable_mac <= {host_enable_mac[0], allow_host_aur};
    wire host_enable = mac_enabled && host_enable_mac[1];

    wire [7:0] mac_rx_tdata, mac_tx_tdata;
    wire mac_rx_tvalid, mac_rx_tlast, mac_rx_tuser;
    wire mac_bad_fcs, mac_bad_frame, mac_tx_underflow;
    wire mac_tx_tvalid, mac_tx_tready, mac_tx_tlast;

    prj14_mac #(.IFG(8'd12), .ENABLE_PADDING(1), .MIN_FRAME_LEN(64)) u_mac (
        .clk(clk_mac), .rst(rst_mac_dp),
        .gmii_rxd(gmii_rxd), .gmii_rx_dv(gmii_rx_dv), .gmii_rx_er(gmii_rx_er),
        .gmii_txd(gmii_txd), .gmii_tx_en(gmii_tx_en), .gmii_tx_er(gmii_tx_er),
        .rx_tdata(mac_rx_tdata), .rx_tvalid(mac_rx_tvalid), .rx_tlast(mac_rx_tlast),
        .rx_tuser(mac_rx_tuser),
        .tx_tdata(mac_tx_tdata), .tx_tvalid(mac_tx_tvalid), .tx_tready(mac_tx_tready),
        .tx_tlast(mac_tx_tlast), .tx_tuser(1'b0),
        .cfg_rx_enable(host_enable), .cfg_tx_enable(1'b1),
        .rx_start_packet(), .rx_error_bad_frame(mac_bad_frame), .rx_error_bad_fcs(mac_bad_fcs),
        .tx_start_packet(), .tx_error_underflow(mac_tx_underflow)
    );

    wire [7:0]  p2_tdata;
    wire        p2_tvalid, p2_tlast, p2_ok;
    wire [11:0] p2_len;

    prj14_p2_classify #(.MAX_PAYLOAD(2048), .UDP_PROTO(8'd17)) u_p2 (
        .clk(clk_mac), .rst(rst_mac_dp), .enable(host_enable),
        .cfg_dst_mac(board_mac), .cfg_local_ip(peer_ip), .cfg_local_port(LOCAL_PORT), .cfg_ethertype(16'h0800),
        .s_tdata(mac_rx_tdata), .s_tvalid(mac_rx_tvalid), .s_tlast(mac_rx_tlast),
        .s_tuser(mac_rx_tuser),
        .m_tdata(p2_tdata), .m_tvalid(p2_tvalid), .m_tlast(p2_tlast),
        .m_ok(p2_ok), .m_len(p2_len),
        .keep_frames(), .drop_frames(), .drop_trunc(), .drop_filter()
    );

    // =========================================================================
    // 入口槽：字节写（clk_mac）/ 字读（clk_aur）
    // =========================================================================
    wire [7:0]  tx_ram_addr;
    wire [63:0] sin_rd_data;
    wire        sin_rd_valid;
    wire        sin_cons_done;
    wire        sin_desc_avail;
    wire [11:0] sin_cur_len;
    wire [31:0] sin_cur_seq;
    wire [15:0] sin_cur_epoch;
    wire [15:0] sin_cnt_pub, sin_cnt_sent;
    wire [15:0] sin_drop_noslot, sin_drop_bad, sin_drop_len;
    wire [5:0]  sin_free_cnt;
    wire sin_publish;
    wire [2:0] sin_reject;

    prj14_slot_in #(.SLOT_NUM(32), .SLOT_IDX_W(5), .WORD_ADDR_W(8), .MAXLEN(2048))
    u_slot_in (
        .clk_wr(clk_mac), .rst_wr(rst_mac_dp),
        .s_tdata(p2_tdata), .s_tvalid(p2_tvalid), .s_tlast(p2_tlast),
        .s_ok(p2_ok), .s_len(p2_len), .epoch(EPOCH),
        .pub_event(sin_publish), .reject_event(sin_reject),
        .cnt_pub(sin_cnt_pub), .cnt_drop_noslot(sin_drop_noslot),
        .cnt_drop_bad(sin_drop_bad), .cnt_drop_len(sin_drop_len), .free_cnt(sin_free_cnt),
        .clk_rd(clk_aur), .rst_rd(rst_aur_dp),
        .rd_addr(tx_ram_addr), .rd_data(sin_rd_data), .rd_valid(sin_rd_valid),
        .cons_done(sin_cons_done), .desc_avail(sin_desc_avail),
        .cur_len(sin_cur_len), .cur_seq(sin_cur_seq), .cur_epoch(sin_cur_epoch),
        .cnt_sent(sin_cnt_sent)
    );

    // =========================================================================
    // 会话
    // =========================================================================
    wire [31:0] cur_session;
    wire        tx_hello_req, tx_credit_req, tx_ack_req, tx_bye_req;
    wire [63:0] tx_hello_cap;
    wire [31:0] tx_credit_val, tx_ack_val;

    wire        rx_pub_valid;
    wire [4:0]  rx_pub_slot;
    wire [15:0] rx_pub_len;
    wire [31:0] rx_pub_seq;
    wire [31:0] rx_pub_session;
    wire [7:0]  rx_pub_type;
    wire        rx_err_pulse;
    wire [3:0]  rx_err_code;

    wire [63:0] sout_ctl_word;
    wire        sout_ctl_valid;

    wire [63:0] au_tx_tdata_i;
    wire        au_tx_tvalid_i, au_tx_tlast_i;
    wire [7:0]  au_tx_tkeep_i;
    wire        tx_busy, tx_done;

    // ---- 信用基线：hs_done 上升沿或会话号变化时重装 slot_out 的累计授予 ----
    // 只认 hs_done 上升沿是不够的：单侧断链重建时，另一侧 hs_done 一直为 1，
    // 它的累计授予不会重装，而重建侧已把已发计数清零 ⇒ 重建侧会按一个过期的大
    // 累计值狂发，把对端槽池打穿。所以两侧都必须在**会话号变化**时重装。
    reg hs_done_d;
    reg [31:0] cur_session_d;
    always @(posedge clk_aur) begin
        if (rst_aur_dp) begin
            hs_done_d     <= 1'b0;
            cur_session_d <= 32'd0;
        end else begin
            hs_done_d     <= hs_done;
            cur_session_d <= cur_session;
        end
    end
    wire hs_rise    = hs_done && !hs_done_d;
    wire sess_chg   = (cur_session != cur_session_d);
    wire rebase     = hs_rise || sess_chg;
    wire grant_rst  = !hs_done;                // 未握手时累计授予恒 0

    // ---- 发给对端的累计空槽数 ----
    wire [31:0] cnt_grant;

    // ---- 会话模块的输出（必须在下面的信用门控之前声明：本文件 `default_nettype none）----
    wire [31:0] snap_credit;
    wire [31:0] snap_ack;
    wire [31:0] exp_seq;
    wire [15:0] ses_cnt_rebuild;
    wire        session_err_pulse;
    wire [3:0]  session_err_code;

    // =========================================================================
    // record_tx + 仲裁器（控制优先、数据其次；数据受远端信用门控）
    // =========================================================================
    reg        p_hello, p_bye, p_credit, p_ack;
    reg [31:0] p_credit_v, p_ack_v;
    reg [31:0] seed_cnt = 32'd0;
    always @(posedge clk_aur) seed_cnt <= seed_cnt + 32'd1;
    wire [31:0] session_seed = seed_cnt;

    wire any_pend = p_hello | p_bye | p_credit | p_ack;

    // ---- 远端信用门控（本轮修正点）----
    reg  [31:0] data_sent_cnt;
    wire [31:0] credit_left  = snap_credit - data_sent_cnt;
    wire        credit_ok    = (snap_credit > data_sent_cnt);
    wire        data_ready   = sin_desc_avail && hs_done && credit_ok && accept_new_tx && !rebase;

    localparam [1:0] A_IDLE = 2'd0, A_PULSE = 2'd1, A_WAIT = 2'd2;
    reg [1:0]  arb_st;
    reg        arb_is_data;
    reg [7:0]  req_type_q;
    reg [15:0] req_len_q;
    reg [31:0] req_seq_q;
    reg [31:0] req_sess_q;

    wire tx_send_req = (arb_st == A_PULSE);
    assign optical_idle = (arb_st == A_IDLE) || !link_up;

    always @(posedge clk_aur) begin
        if (rst_aur_dp) begin
            arb_st      <= A_IDLE;
            arb_is_data <= 1'b0;
            req_type_q  <= 8'd0;
            req_len_q   <= 16'd0;
            req_seq_q   <= 32'd0;
            req_sess_q  <= 32'd0;
            data_sent_cnt <= 32'd0;
            p_hello     <= 1'b0;
            p_bye       <= 1'b0;
            p_credit    <= 1'b0;
            p_ack       <= 1'b0;
            p_credit_v  <= 32'd0;
            p_ack_v     <= 32'd0;
        end else begin
            // 断链/未握手/换会话期间清零，重建后与对端从同一零点重新对齐
            if (!hs_done || sess_chg) data_sent_cnt <= 32'd0;

            // 锁存会话模块的请求（单拍脉冲，而 record_tx 可能正忙）
            if (tx_hello_req)  p_hello  <= 1'b1;
            if (tx_bye_req)    p_bye    <= 1'b1;
            if (tx_credit_req) begin p_credit <= 1'b1; p_credit_v <= tx_credit_val; end
            if (tx_ack_req)    begin p_ack    <= 1'b1; p_ack_v    <= tx_ack_val;    end

            case (arb_st)
                A_IDLE: begin
                    if (any_pend && accept_new_tx) begin
                        arb_is_data <= 1'b0;
                        req_type_q  <= p_hello  ? `P14_TYPE_HELLO  :
                                       p_bye    ? `P14_TYPE_BYE    :
                                       p_credit ? `P14_TYPE_CREDIT : `P14_TYPE_ACK;
                        req_len_q   <= p_hello ? 16'd8 : 16'd0;
                        req_seq_q   <= p_hello  ? 32'd0 :
                                       p_bye    ? 32'd0 :
                                       p_credit ? p_credit_v : p_ack_v;
                        req_sess_q  <= cur_session;
                        arb_st      <= A_PULSE;
                        if      (p_hello)  p_hello  <= 1'b0;
                        else if (p_bye)    p_bye    <= 1'b0;
                        else if (p_credit) p_credit <= 1'b0;
                        else               p_ack    <= 1'b0;
                    end else if (data_ready) begin
                        arb_is_data   <= 1'b1;
                        req_type_q    <= `P14_TYPE_DATA;
                        req_len_q     <= {4'd0, sin_cur_len};
                        req_seq_q     <= data_sent_cnt;
                        req_sess_q    <= cur_session;
                        data_sent_cnt <= data_sent_cnt + 32'd1;
                        arb_st        <= A_PULSE;
                    end
                end
                A_PULSE: begin
                    arb_st <= A_WAIT;
                end
                A_WAIT: begin
                    if (tx_done) arb_st <= A_IDLE;
                end
                default: arb_st <= A_IDLE;
            endcase
        end
    end

    // 帧被 record_tx 吃干之后才回收入口槽
    assign sin_cons_done = (arb_st == A_WAIT) && tx_done && arb_is_data;

    record_tx #(.SLOT_WORD_ADDR_W(8)) u_record_tx (
        .clk          (clk_aur),
        .rst          (rst_aur_dp),
        .send_req     (tx_send_req),
        .req_type     (req_type_q),
        .req_slot     (5'd0),                 // record_tx 内部未使用（仅端口表 1 处）
        .req_len      (req_len_q),
        .req_seq      (req_seq_q),
        .req_session  (req_sess_q),
        .req_config_id(CONFIG_ID),
        .req_role     (role),
        .cap_word     (tx_hello_cap),
        .ram_addr     (tx_ram_addr),
        .ram_rdata    (sin_rd_data),
        .m_tdata      (au_tx_tdata_i),
        .m_tvalid     (au_tx_tvalid_i),
        .m_tready     (au_tx_tready),
        .m_tlast      (au_tx_tlast_i),
        .m_tkeep      (au_tx_tkeep_i),
        .busy         (tx_busy),
        .done_pulse   (tx_done)
    );

    assign au_tx_tdata = au_tx_tdata_i;
    assign au_tx_tvalid = au_tx_tvalid_i;
    assign au_tx_tlast = au_tx_tlast_i;
    assign au_tx_tkeep = au_tx_tkeep_i;

    // =========================================================================
    // record_rx：Aurora RX → 字写出口槽
    // =========================================================================
    wire [7:0]  sout_w_addr;
    wire [63:0] sout_w_data;
    wire        sout_w_we;
    wire        sout_slot_avail;
    wire [4:0]  sout_rx_slot;
    wire [15:0] sout_cnt_pub, sout_cnt_ctl, sout_cnt_noslot;
    wire [5:0]  sout_free_cnt;
    wire        m_tvalid, m_tlast, m_tready;
    wire [7:0]  m_tdata;
    wire [11:0] m_len;
    wire [31:0] m_seq;
    wire [15:0] sout_cnt_sent;
    wire sout_publish, sout_no_slot;

    record_rx #(.SLOT_WORD_ADDR_W(8)) u_record_rx (
        .clk          (clk_aur),
        .rst          (rst_aur_dp),
        .s_tdata      (au_rx_tdata),
        .s_tvalid     (au_rx_tvalid && aur_enabled),
        .s_tready     (),                     // Aurora RX 无反压
        .s_tlast      (au_rx_tlast),
        .s_tkeep      (au_rx_tkeep),
        .rx_slot      (sout_rx_slot),
        .slot_avail   (sout_slot_avail),
        .cur_session  (cur_session),
        .sess_chk_en  (hs_done),
        .ram_addr     (sout_w_addr),
        .ram_wdata    (sout_w_data),
        .ram_we       (sout_w_we),
        .pub_valid    (rx_pub_valid),
        .pub_slot     (rx_pub_slot),
        .pub_session  (rx_pub_session),
        .pub_len      (rx_pub_len),
        .pub_seq      (rx_pub_seq),
        .pub_type     (rx_pub_type),
        .err_pulse    (rx_err_pulse),
        .err_code     (rx_err_code)
    );

    // =========================================================================
    // 出口槽：字写（clk_aur）/ 字节读（clk_mac）
    // =========================================================================
    prj14_slot_out #(.SLOT_NUM(32), .SLOT_IDX_W(5), .WORD_ADDR_W(8), .MAXLEN(2048))
    u_slot_out (
        .clk_wr(clk_aur), .rst_wr(rst_aur_dp),
        .w_addr(sout_w_addr), .w_data(sout_w_data), .w_we(sout_w_we),
        .pub_valid(rx_pub_valid && (hs_done || rx_pub_type != `P14_TYPE_DATA)), .pub_len(rx_pub_len), .pub_seq(rx_pub_seq),
        .pub_epoch(EPOCH), .pub_push(rx_pub_type == `P14_TYPE_DATA),
        .slot_avail(sout_slot_avail), .rx_slot(sout_rx_slot),
        .ctl_word(sout_ctl_word), .ctl_valid(sout_ctl_valid),
        .pub_event(sout_publish), .no_slot_event(sout_no_slot),
        .cnt_pub(sout_cnt_pub), .cnt_ctl(sout_cnt_ctl),
        .cnt_drop_noslot(sout_cnt_noslot), .free_cnt(sout_free_cnt),
        .grant_base(rebase), .grant_rst(grant_rst), .cnt_grant(cnt_grant),
        .clk_rd(clk_mac), .rst_rd(rst_mac_dp),
        .m_tvalid(m_tvalid), .m_tdata(m_tdata), .m_tlast(m_tlast),
        .m_tready(m_tready), .m_len(m_len), .m_seq(m_seq), .cnt_sent(sout_cnt_sent)
    );

    // Start the MAC only after slot_out has prefetched its first IP word.
    // It holds that word throughout the Ethernet header handshakes.
    reg [3:0] eth_pos;
    reg eth_started;
    wire l2 = eth_pos < 4'd14;
    wire [111:0] eth_header = {host_mac, board_mac, 16'h0800};
    assign mac_tx_tdata  = l2 ? eth_header[111 - eth_pos*8 -: 8] : m_tdata;
    assign mac_tx_tvalid = m_tvalid && (eth_started || host_enable);
    assign mac_tx_tlast  = !l2 && m_tlast;
    assign m_tready      = !l2 && mac_tx_tready;
    assign mac_drained = !eth_started && !gmii_tx_en;
    always @(posedge clk_mac) begin
        if (rst_mac_dp) begin
            eth_pos <= 4'd0;
            eth_started <= 1'b0;
        end else begin
            // The MAC starts preamble before asserting TREADY. Remember
            // the offer so a role change cannot retract that first byte.
            if (mac_tx_tvalid) eth_started <= 1'b1;
            if (mac_tx_tvalid && mac_tx_tready) begin
                if (mac_tx_tlast) begin
                    eth_pos <= 4'd0;
                    eth_started <= 1'b0;
                end else if (l2) eth_pos <= eth_pos + 4'd1;
            end
        end
    end

    // =========================================================================
    // frames_done 跨域：clk_mac 的 sout_cnt_sent → clk_aur 的等价计数
    // （toggle 跨域，理由见文件头 2）
    // =========================================================================
    reg mac_sent_tgl = 1'b0;
    always @(posedge clk_mac)
        if (!rst_mac_dp && m_tvalid && m_tready && m_tlast)
            mac_sent_tgl <= ~mac_sent_tgl;

    (* ASYNC_REG = "TRUE" *) reg [1:0] aur_tgl_sync = 2'b00;
    reg aur_tgl_seen = 1'b0;
    reg [31:0] aur_frames_done;
    always @(posedge clk_aur) begin
        aur_tgl_sync <= {aur_tgl_sync[0], mac_sent_tgl};
        aur_tgl_seen <= aur_tgl_sync[1];
        if (rst_aur_dp) aur_frames_done <= 32'd0;
        else if (aur_tgl_sync[1] != aur_tgl_seen)
            aur_frames_done <= aur_frames_done + 32'd1;
    end

    // =========================================================================
    // 错误计数（给 VIO / 计分板）
    // =========================================================================
    reg [15:0] cnt_rx_err, cnt_sess_err;
    always @(posedge clk_aur) begin
        if (rst_aur_dp) begin
            cnt_rx_err   <= 16'd0;
            cnt_sess_err <= 16'd0;
        end else begin
            if (rx_err_pulse)                          cnt_rx_err   <= cnt_rx_err   + 16'd1;
            // 会话模块的 err_pulse 覆盖 HELLO/DATA 的错配；只统计会话类的（≠CRC/结构）
            if (session_err_pulse)                     cnt_sess_err <= cnt_sess_err + 16'd1;
        end
    end

    // =========================================================================
    // 会话模块
    // =========================================================================
    prj14_session u_ses (
        .clk(clk_aur), .rst(rst_aur_dp),
        .role(role), .config_id(CONFIG_ID), .session_seed(session_seed),
        .link_up(link_up),
        .r_valid(rx_pub_valid), .r_type(rx_pub_type), .r_session(rx_pub_session),
        .r_seq(rx_pub_seq), .r_hello(sout_ctl_word),
        .credit_grant(cnt_grant),
        .frames_done(aur_frames_done),
        .frames_rx(sin_cnt_sent),
        .cur_session(cur_session), .hs_done(hs_done),
        .tx_type_ctl(), .tx_hello_req(tx_hello_req), .tx_hello_cap(tx_hello_cap),
        .tx_credit_req(tx_credit_req), .tx_credit_val(tx_credit_val),
        .tx_ack_req(tx_ack_req), .tx_ack_val(tx_ack_val), .tx_bye_req(tx_bye_req),
        .cnt_data_ok(), .cnt_data_bad_sess(), .cnt_data_gap(),
        .cnt_hello_ok(), .cnt_hello_bad(), .cnt_credit(), .cnt_ack(), .cnt_bye(),
        .cnt_rebuild(ses_cnt_rebuild), .err_code(session_err_code), .err_pulse(session_err_pulse),
        .snap_credit(snap_credit), .snap_ack(snap_ack), .exp_seq(exp_seq)
    );

    // =========================================================================
    // 观测
    // =========================================================================
    // Event counts and byte sums belong to the domain where the event commits.
    // These lifetime counters retain context through a role or link rebuild.
    reg [31:0] ge_rx_ok = 0, ge_rx_fcs = 0, ge_rx_phy = 0, ge_rx_bad = 0;
    reg [31:0] admitted = 0, reject_full = 0, reject_bad = 0, reject_len = 0;
    reg [31:0] ge_tx_ok = 0, ge_tx_underflow = 0;
    reg [63:0] in_ip_bytes = 0, out_ip_bytes = 0;
    reg [11:0] out_frame_len = 0;
    reg [5:0] in_min_free = 6'd32;
    reg rx_dv_d = 0, rx_er_seen = 0, tx_en_d = 0, tx_er_seen = 0;

    always @(posedge clk_mac) begin
        if (rst_mac_dp) begin
            rx_dv_d <= 0; rx_er_seen <= 0;
            tx_en_d <= 0; tx_er_seen <= 0;
        end else begin
            rx_dv_d <= gmii_rx_dv;
            tx_en_d <= gmii_tx_en;
            rx_er_seen <= gmii_rx_dv && (gmii_rx_er || rx_er_seen);
            tx_er_seen <= gmii_tx_en && (gmii_tx_er || tx_er_seen);
            if (rx_dv_d && !gmii_rx_dv && rx_er_seen) ge_rx_phy <= ge_rx_phy + 1;
            if (mac_rx_tvalid && mac_rx_tlast && !mac_rx_tuser) ge_rx_ok <= ge_rx_ok + 1;
            if (mac_bad_fcs) ge_rx_fcs <= ge_rx_fcs + 1;
            if (mac_bad_frame) ge_rx_bad <= ge_rx_bad + 1;
            if (sin_publish) begin
                admitted <= admitted + 1;
                in_ip_bytes <= in_ip_bytes + {52'd0, p2_len};
            end
            if (sin_reject[0]) reject_full <= reject_full + 1;
            if (sin_reject[1]) reject_bad <= reject_bad + 1;
            if (sin_reject[2]) reject_len <= reject_len + 1;
            if (sin_free_cnt < in_min_free) in_min_free <= sin_free_cnt;
            if (m_tvalid && m_tready && m_tlast) out_frame_len <= m_len;
            if (mac_tx_underflow) ge_tx_underflow <= ge_tx_underflow + 1;
            if (tx_en_d && !gmii_tx_en && !tx_er_seen) begin
                ge_tx_ok <= ge_tx_ok + 1;
                out_ip_bytes <= out_ip_bytes + {52'd0, out_frame_len};
            end
        end
    end

    reg [31:0] opt_tx_frames = 0, opt_rx_frames = 0;
    reg [63:0] opt_tx_bytes = 0, opt_rx_bytes = 0;
    reg [31:0] opt_bad_crc = 0, opt_bad_record = 0, opt_seq_gap = 0;
    reg [31:0] opt_no_slot = 0, session_changes = 0;
    reg [5:0] out_min_free = 6'd32;
    reg [31:0] last_live_session = 0;

    always @(posedge clk_aur) begin
        if (!rst_aur_dp) begin
            if (hs_done && cur_session != last_live_session) begin
                last_live_session <= cur_session;
                session_changes <= session_changes + 1;
            end
            if (sin_cons_done) begin
                opt_tx_frames <= opt_tx_frames + 1;
                opt_tx_bytes <= opt_tx_bytes + {48'd0, req_len_q};
            end
            if (sout_publish) begin
                opt_rx_frames <= opt_rx_frames + 1;
                opt_rx_bytes <= opt_rx_bytes + {48'd0, rx_pub_len};
                if (rx_pub_seq != exp_seq) opt_seq_gap <= opt_seq_gap + 1;
            end
            if (rx_err_pulse) begin
                if (rx_err_code == 4'd7) opt_bad_crc <= opt_bad_crc + 1;
                else if (rx_err_code != 4'd10) opt_bad_record <= opt_bad_record + 1;
            end
            if (sout_no_slot || (rx_err_pulse && rx_err_code == 4'd10)) opt_no_slot <= opt_no_slot + 1;
            if (sout_free_cnt < out_min_free) out_min_free <= sout_free_cnt;
        end
    end

    // Low word first within each bank. Keep software and VIO slicing in lockstep.
    assign dbg_rx_mac_errors = {mac_bad_frame, mac_bad_fcs};
    assign stats_mac = {{26'd0, in_min_free}, out_ip_bytes, ge_tx_underflow, ge_tx_ok,
                        reject_len, reject_bad, reject_full, in_ip_bytes,
                        admitted, ge_rx_bad, ge_rx_phy, ge_rx_fcs, ge_rx_ok};
    assign stats_aur = {cnt_grant, snap_credit, credit_left,
                        {20'd0, out_min_free, sout_free_cnt}, session_changes, cur_session,
                        opt_no_slot, opt_seq_gap, opt_bad_record, opt_bad_crc,
                        opt_rx_bytes, opt_tx_bytes, opt_rx_frames, opt_tx_frames};

    assign dbg_role       = {aur_enabled, role, accept_new_tx};
    assign dbg_session    = cur_session;
    assign dbg_hs_done    = hs_done;
    assign dbg_credit     = snap_credit;
    assign dbg_credit_left= credit_left;
    assign dbg_data_sent  = data_sent_cnt;
    assign dbg_grant      = cnt_grant;
    assign dbg_credit_zero= ~credit_ok;
    assign dbg_in_pub     = sin_cnt_pub;
    assign dbg_in_sent    = sin_cnt_sent;
    assign dbg_out_pub    = sout_cnt_pub;
    assign dbg_out_sent   = sout_cnt_sent;
    assign dbg_drop_in_noslot = sin_drop_noslot;
    assign dbg_drop_in_bad    = sin_drop_bad;
    assign dbg_drop_in_len    = sin_drop_len;
    assign dbg_drop_out_noslot= sout_cnt_noslot;
    assign dbg_rx_err     = cnt_rx_err;
    assign dbg_sess_err   = cnt_sess_err;
    assign dbg_rebuild    = ses_cnt_rebuild;
    assign dbg_out_free   = sout_free_cnt;
    assign dbg_tx_busy    = tx_busy;

endmodule

`default_nettype wire
