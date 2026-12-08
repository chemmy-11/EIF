//=============================================================================
// relay3_core.v — prj15 v2.0 中继板 B 数据面（三光口 + GE1，常开固定转发）
//-----------------------------------------------------------------------------
// 四条固定通路（issue #24 "源码改动规格" 表，一等一对应）：
//   P1  B.SFPA RX ──beat FIFO──> B.SFPB TX        （L1 → L2，逐 beat 透传）
//   P2  B.SFPC RX ──beat FIFO──> unpack ─> 加 14 B 头 ─> B.GE1 TX
//   P3  B.GE1 RX  ─> 整帧缓冲 ─> IPv4 提取 ─> 8→64 打包 ─> beat FIFO ─> B.SFPC TX
//   P4  B.SFPB RX ──beat FIFO──> B.SFPA TX        （L2 反向 → L1 反向）
//
// 结构性约束（靠连线，不靠配置）：
//   · SFPC RX **唯一**出口是 GE1 TX（P2），不进入任何中继发送队列；
//   · GE1 RX 只有 dst_ip == PEER_IP 的 IPv4 包进入 P3，其余按原因计数丢弃；
//   · A↔B 两条通路逐 beat 透传，不改一个字节 —— 源板 A（冻结 D-fix a4d558b9）
//     的 L1 协议端到端不变。
//
// 队列（issue #24 要求"明确数据实际经过的队列"）：本版**不用 DDR**，全部片上：
//   4 × 73 bit × 1024 beat 异步 FIFO（帧保留式，relay3_beat_fifo.v）
//   1 × 2×2048 B 整帧乒乓缓冲（relay3_rx_buf.v）
//   DDR 任务容量 / TxGate / 双板时窗控制属后续阶段，本版不做。
//
// 计数（issue #24 §2）：每域独立计数，PC 侧读 VIO 前后差值即可对账；
//   各域 status 字带 16 bit 时基，便于把读数关联到试次起止。
//=============================================================================
`timescale 1ns / 1ps

module relay3_core #(
    parameter [47:0] BOARD_MAC = 48'h02_00_00_00_0B_01,
    parameter [31:0] PEER_IP   = {8'd10, 8'd10, 8'd0, 8'd1},
    parameter [47:0] PC_MAC    = 48'hA8_2B_DD_76_DF_A2
) (
    // ---- 时钟 / 复位（异步低有效）----
    input  wire        clk_mac,
    input  wire        rst_mac_n,
    input  wire        clk_a,
    input  wire        rst_a_n,
    input  wire        clk_b,
    input  wire        rst_b_n,
    input  wire        clk_c,
    input  wire        rst_c_n,

    // ---- GE1 GMII ----
    input  wire [7:0]  gmii_rxd,
    input  wire        gmii_rx_dv,
    input  wire        gmii_rx_er,
    output wire [7:0]  gmii_txd,
    output wire        gmii_tx_en,
    output wire        gmii_tx_er,

    // ---- Aurora A（对源板 A，L1）----
    input  wire [63:0] a_rx_tdata,
    input  wire [7:0]  a_rx_tkeep,
    input  wire        a_rx_tlast,
    input  wire        a_rx_tvalid,
    output wire [63:0] a_tx_tdata,
    output wire [7:0]  a_tx_tkeep,
    output wire        a_tx_tlast,
    output wire        a_tx_tvalid,
    input  wire        a_tx_tready,

    // ---- Aurora B（L2 出）----
    input  wire [63:0] b_rx_tdata,
    input  wire [7:0]  b_rx_tkeep,
    input  wire        b_rx_tlast,
    input  wire        b_rx_tvalid,
    output wire [63:0] b_tx_tdata,
    output wire [7:0]  b_tx_tkeep,
    output wire        b_tx_tlast,
    output wire        b_tx_tvalid,
    input  wire        b_tx_tready,

    // ---- Aurora C（L2 回）----
    input  wire [63:0] c_rx_tdata,
    input  wire [7:0]  c_rx_tkeep,
    input  wire        c_rx_tlast,
    input  wire        c_rx_tvalid,
    output wire [63:0] c_tx_tdata,
    output wire [7:0]  c_tx_tkeep,
    output wire        c_tx_tlast,
    output wire        c_tx_tvalid,
    input  wire        c_tx_tready,

    // ---- 链路状态（各自 user_clk 域产生；跨域由本模块内 2FF 处理）----
    input  wire        a_link_up,
    input  wire        a_lane_up,
    input  wire        a_hard_err,
    input  wire        a_soft_err,
    input  wire        a_pll_lock,
    input  wire        b_link_up,
    input  wire        b_lane_up,
    input  wire        b_hard_err,
    input  wire        b_soft_err,
    input  wire        b_pll_lock,
    input  wire        c_link_up,
    input  wire        c_lane_up,
    input  wire        c_hard_err,
    input  wire        c_soft_err,
    input  wire        c_pll_lock,

    // ---- 观测（每域 8×32 bit；mac 域 9×32 bit）----
    output wire [255:0] sts_a,
    output wire [255:0] sts_b,
    output wire [255:0] sts_c,
    output wire [351:0] sts_mac,

    // ---- LED ----
    output wire        led_link,
    output wire        led_act
);

    // =========================================================================
    // 跨域：链路丢失标志（2FF）
    // =========================================================================
    (* ASYNC_REG = "TRUE" *) reg [1:0] a_up_b, b_up_a, c_up_mac;
    always @(posedge clk_b or negedge rst_b_n)
        if (!rst_b_n) a_up_b <= 2'b00; else a_up_b <= {a_up_b[0], a_link_up};
    always @(posedge clk_a or negedge rst_a_n)
        if (!rst_a_n) b_up_a <= 2'b00; else b_up_a <= {b_up_a[0], b_link_up};
    always @(posedge clk_mac or negedge rst_mac_n)
        if (!rst_mac_n) c_up_mac <= 2'b00; else c_up_mac <= {c_up_mac[0], c_link_up};

    // =========================================================================
    // GE1 MAC
    // =========================================================================
    wire [7:0] mac_rx_data;
    wire       mac_rx_valid, mac_rx_last, mac_rx_user;
    wire [7:0] mac_tx_data;
    wire       mac_tx_valid, mac_tx_ready, mac_tx_last;
    wire       mac_rx_start, mac_rx_bad_frame, mac_rx_bad_fcs, mac_tx_start, mac_tx_underflow;

    relay3_mac u_mac (
        .clk              (clk_mac),
        .rst              (~rst_mac_n),
        .gmii_rxd         (gmii_rxd),
        .gmii_rx_dv       (gmii_rx_dv),
        .gmii_rx_er       (gmii_rx_er),
        .gmii_txd         (gmii_txd),
        .gmii_tx_en       (gmii_tx_en),
        .gmii_tx_er       (gmii_tx_er),
        .rx_tdata         (mac_rx_data),
        .rx_tvalid        (mac_rx_valid),
        .rx_tlast         (mac_rx_last),
        .rx_tuser         (mac_rx_user),
        .tx_tdata         (mac_tx_data),
        .tx_tvalid        (mac_tx_valid),
        .tx_tready        (mac_tx_ready),
        .tx_tlast         (mac_tx_last),
        .tx_tuser         (1'b0),
        .rx_start_packet  (mac_rx_start),
        .rx_error_bad_frame (mac_rx_bad_frame),
        .rx_error_bad_fcs (mac_rx_bad_fcs),
        .tx_start_packet  (mac_tx_start),
        .tx_error_underflow (mac_tx_underflow)
    );

    // =========================================================================
    // P3 前半：GE1 RX → 整帧缓冲 → IPv4 提取
    // =========================================================================
    reg  rx_in_frame;
    wire rx_sop = mac_rx_valid & ~rx_in_frame;
    wire rx_eop = mac_rx_valid & mac_rx_last;

    always @(posedge clk_mac or negedge rst_mac_n) begin
        if (!rst_mac_n) rx_in_frame <= 1'b0;
        else if (mac_rx_valid) rx_in_frame <= ~mac_rx_last;
    end

    wire [7:0]  rxb_data;
    wire        rxb_valid, rxb_sop, rxb_eop, rxb_bad, rxb_ready;
    wire [31:0] rxb_frames, rxb_drop, rxb_bytes;

    relay3_rx_buf #(.DEPTH(2048)) u_rxbuf (
        .clk      (clk_mac),
        .rst_n    (rst_mac_n),
        .s_valid  (mac_rx_valid),
        .s_data   (mac_rx_data),
        .s_sop    (rx_sop),
        .s_eop    (rx_eop),
        .s_bad    (mac_rx_user),
        .m_valid  (rxb_valid),
        .m_data   (rxb_data),
        .m_sop    (rxb_sop),
        .m_eop    (rxb_eop),
        .m_bad    (rxb_bad),
        .m_ready  (rxb_ready),
        .o_frames (rxb_frames),
        .o_drop_frames (rxb_drop),
        .o_bytes  (rxb_bytes)
    );

    wire        ext_s_ready;
    wire        ext_m_valid, ext_m_sop, ext_m_eop;
    wire [7:0]  ext_m_data;
    wire [31:0] ext_m_ip_dst;
    wire        ext_o_frame, ext_o_parse, ext_o_drop;
    wire [3:0]  ext_o_reason;

    // 坏帧不进 extract：在缓冲层面直接排空，保持 extract 的帧序列干净
    wire        ext_s_valid = rxb_valid & ~rxb_bad;
    assign rxb_ready = rxb_bad ? 1'b1 : ext_s_ready;

    ipv4_packet_extract #(
        .MAX_IP_LEN (16'd1500),
        .BOARD_MAC  (BOARD_MAC)
    ) u_extract (
        .clk        (clk_mac),
        .rst_n      (rst_mac_n),
        .s_valid    (ext_s_valid),
        .s_ready    (ext_s_ready),
        .s_data     (rxb_data),
        .s_sop      (rxb_sop),
        .s_eop      (rxb_eop),
        .m_valid    (ext_m_valid),
        .m_ready    (1'b1),
        .m_data     (ext_m_data),
        .m_sop      (ext_m_sop),
        .m_eop      (ext_m_eop),
        .m_ip_src   (),
        .m_ip_dst   (ext_m_ip_dst),
        .m_total_len(),
        .m_ip_id    (),
        .m_csum     (),
        .m_proto    (),
        .m_ttl      (),
        .m_tos      (),
        .m_ihl      (),
        .m_ip_flags (),
        .m_frag_off (),
        .m_is_fragment(),
        .o_frame_pulse (ext_o_frame),
        .o_parse_pulse (ext_o_parse),
        .o_drop_pulse  (ext_o_drop),
        .o_drop_reason (ext_o_reason)
    );

    // =========================================================================
    // P3 后半：IPv4 包 → 8→64 打包 → m2c FIFO → SFP C TX
    // =========================================================================
    wire [63:0] m2c_tdata;
    wire [7:0]  m2c_tkeep;
    wire        m2c_tlast, m2c_tvalid, m2c_tready;
    wire [10:0] m2c_wr_level;

    wire [63:0] pack_tdata;
    wire [7:0]  pack_tkeep;
    wire        pack_tlast, pack_tvalid;
    wire [15:0] pack_frames;
    wire        pack_ovf;

    reg  fwd_active;
    wire dst_ok   = (ext_m_ip_dst == PEER_IP);
    wire space_ok = (m2c_wr_level <= (11'd1024 - 11'd400));
    wire accept_now = dst_ok & space_ok;
    wire fwd_cur  = ext_m_sop ? accept_now : fwd_active;

    always @(posedge clk_mac or negedge rst_mac_n) begin
        if (!rst_mac_n) fwd_active <= 1'b0;
        else if (ext_m_valid) begin
            if (ext_m_sop)     fwd_active <= accept_now;
            else if (ext_m_eop) fwd_active <= 1'b0;
        end
    end

    axis_word_pack u_pack (
        .clk         (clk_mac),
        .rst         (~rst_mac_n),
        .in_data     (ext_m_data),
        .in_valid    (ext_m_valid & fwd_cur),
        .m_tdata     (pack_tdata),
        .m_tkeep     (pack_tkeep),
        .m_tlast     (pack_tlast),
        .m_tvalid    (pack_tvalid),
        .m_tready    (1'b1),
        .o_frame_cnt (pack_frames),
        .o_overflow  (pack_ovf)
    );

    relay3_beat_fifo #(.AW(10), .MAX_BEATS(400)) u_m2c (
        .wr_clk        (clk_mac),
        .wr_rst_n      (rst_mac_n),
        .s_tdata       (pack_tdata),
        .s_tkeep       (pack_tkeep),
        .s_tlast       (pack_tlast),
        .s_tvalid      (pack_tvalid),
        .o_drop_frames (),
        .o_drop_beats  (),
        .o_wr_frames   (),
        .o_peak_level  (),
        .wr_level_o    (m2c_wr_level),
        .rd_clk        (clk_c),
        .rd_rst_n      (rst_c_n),
        .flush         (1'b0),
        .m_tdata       (m2c_tdata),
        .m_tkeep       (m2c_tkeep),
        .m_tlast       (m2c_tlast),
        .m_tvalid      (m2c_tvalid),
        .m_tready      (m2c_tready),
        .o_flush_frames(),
        .rd_level_o    ()
    );

    assign c_tx_tdata  = m2c_tdata;
    assign c_tx_tkeep  = m2c_tkeep;
    assign c_tx_tlast  = m2c_tlast;
    assign c_tx_tvalid = m2c_tvalid;
    assign m2c_tready  = c_tx_tready;

    // =========================================================================
    // P2：SFP C RX → c2m FIFO → unpack → 加头 → GE1 TX
    // =========================================================================
    wire [63:0] c2m_tdata;
    wire [7:0]  c2m_tkeep;
    wire        c2m_tlast, c2m_tvalid, c2m_tready;
    wire [10:0] c2m_rd_level;
    wire [31:0] c2m_flush_frames, c2m_drop_frames;

    relay3_beat_fifo #(.AW(10), .MAX_BEATS(320)) u_c2m (
        .wr_clk        (clk_c),
        .wr_rst_n      (rst_c_n),
        .s_tdata       (c_rx_tdata),
        .s_tkeep       (c_rx_tkeep),
        .s_tlast       (c_rx_tlast),
        .s_tvalid      (c_rx_tvalid),
        .o_drop_frames (c2m_drop_frames),
        .o_drop_beats  (),
        .o_wr_frames   (),
        .o_peak_level  (),
        .wr_level_o    (),
        .rd_clk        (clk_mac),
        .rd_rst_n      (rst_mac_n),
        .flush         (~c_up_mac[1]),
        .m_tdata       (c2m_tdata),
        .m_tkeep       (c2m_tkeep),
        .m_tlast       (c2m_tlast),
        .m_tvalid      (c2m_tvalid),
        .m_tready      (c2m_tready),
        .o_flush_frames(c2m_flush_frames),
        .rd_level_o    (c2m_rd_level)
    );

    wire [7:0] up_data;
    wire       up_valid, up_sop, up_eop, up_ready;

    axis_word_unpack_f u_unpack (
        .clk       (clk_mac),
        .rst       (~rst_mac_n),
        .s_tdata   (c2m_tdata),
        .s_tkeep   (c2m_tkeep),
        .s_tlast   (c2m_tlast),
        .s_tvalid  (c2m_tvalid),
        .s_tready  (c2m_tready),
        .m_data    (up_data),
        .m_valid   (up_valid),
        .m_sop     (up_sop),
        .m_eop     (up_eop),
        .m_ready   (up_ready),
        .o_frames  (),
        .o_bytes   (),
        .o_bad_keep()
    );

    wire [7:0] rw_data;
    wire       rw_valid, rw_eop, rw_ready;

    relay3_rewrap #(
        .SRC_MAC (BOARD_MAC),
        .DST_MAC (PC_MAC)
    ) u_rewrap (
        .clk     (clk_mac),
        .rst_n   (rst_mac_n),
        .s_valid (up_valid),
        .s_ready (up_ready),
        .s_data  (up_data),
        .s_sop   (up_sop),
        .s_eop   (up_eop),
        .m_valid (rw_valid),
        .m_data  (rw_data),
        .m_sop   (),
        .m_eop   (rw_eop),
        .m_ready (rw_ready)
    );

    assign mac_tx_data  = rw_data;
    assign mac_tx_valid = rw_valid;
    assign mac_tx_last  = rw_eop;
    assign rw_ready     = mac_tx_ready;

    // =========================================================================
    // P1 / P4：A↔B 逐 beat 透传
    // =========================================================================
    wire [63:0] a2b_tdata, b2a_tdata;
    wire [7:0]  a2b_tkeep, b2a_tkeep;
    wire        a2b_tlast, a2b_tvalid, a2b_tready;
    wire        b2a_tlast, b2a_tvalid, b2a_tready;
    wire [10:0] a2b_wr_level, b2a_wr_level;
    wire [31:0] a2b_drop_frames, b2a_drop_frames;
    wire [31:0] a2b_flush_frames, b2a_flush_frames;

    relay3_beat_fifo #(.AW(10), .MAX_BEATS(320)) u_a2b (
        .wr_clk        (clk_a),
        .wr_rst_n      (rst_a_n),
        .s_tdata       (a_rx_tdata),
        .s_tkeep       (a_rx_tkeep),
        .s_tlast       (a_rx_tlast),
        .s_tvalid      (a_rx_tvalid),
        .o_drop_frames (a2b_drop_frames),
        .o_drop_beats  (),
        .o_wr_frames   (),
        .o_peak_level  (),
        .wr_level_o    (a2b_wr_level),
        .rd_clk        (clk_b),
        .rd_rst_n      (rst_b_n),
        .flush         (~a_up_b[1]),
        .m_tdata       (a2b_tdata),
        .m_tkeep       (a2b_tkeep),
        .m_tlast       (a2b_tlast),
        .m_tvalid      (a2b_tvalid),
        .m_tready      (a2b_tready),
        .o_flush_frames(a2b_flush_frames),
        .rd_level_o    ()
    );

    relay3_beat_fifo #(.AW(10), .MAX_BEATS(320)) u_b2a (
        .wr_clk        (clk_b),
        .wr_rst_n      (rst_b_n),
        .s_tdata       (b_rx_tdata),
        .s_tkeep       (b_rx_tkeep),
        .s_tlast       (b_rx_tlast),
        .s_tvalid      (b_rx_tvalid),
        .o_drop_frames (b2a_drop_frames),
        .o_drop_beats  (),
        .o_wr_frames   (),
        .o_peak_level  (),
        .wr_level_o    (b2a_wr_level),
        .rd_clk        (clk_a),
        .rd_rst_n      (rst_a_n),
        .flush         (~b_up_a[1]),
        .m_tdata       (b2a_tdata),
        .m_tkeep       (b2a_tkeep),
        .m_tlast       (b2a_tlast),
        .m_tvalid      (b2a_tvalid),
        .m_tready      (b2a_tready),
        .o_flush_frames(b2a_flush_frames),
        .rd_level_o    ()
    );

    assign b_tx_tdata  = a2b_tdata;
    assign b_tx_tkeep  = a2b_tkeep;
    assign b_tx_tlast  = a2b_tlast;
    assign b_tx_tvalid = a2b_tvalid;
    assign a2b_tready  = b_tx_tready;

    assign a_tx_tdata  = b2a_tdata;
    assign a_tx_tkeep  = b2a_tkeep;
    assign a_tx_tlast  = b2a_tlast;
    assign a_tx_tvalid = b2a_tvalid;
    assign b2a_tready  = a_tx_tready;

    // =========================================================================
    // 计数器
    // =========================================================================
    reg [31:0] a_rx_frames, a_rx_bytes, a_tx_frames, a_tx_bytes, a_tick;
    reg [31:0] b_rx_frames, b_rx_bytes, b_tx_frames, b_tx_bytes, b_tick;
    reg [31:0] c_rx_frames, c_rx_bytes, c_tx_frames, c_tx_bytes, c_tick_c;
    reg [31:0] m_ge_rx_frames, m_ge_rx_bytes, m_ge_rx_bad, m_ge_drop_dst, m_ge_drop_struct;
    reg [31:0] m_ge_drop_space, m_ack_fwd, m_ge_tx_frames, m_ge_tx_bytes, m_ge_tx_uf, m_tick;

    always @(posedge clk_a or negedge rst_a_n) begin
        if (!rst_a_n) begin
            a_rx_frames <= 0; a_rx_bytes <= 0; a_tx_frames <= 0; a_tx_bytes <= 0; a_tick <= 0;
        end
        else begin
            a_tick <= a_tick + 32'd1;
            if (a_rx_tvalid) begin
                a_rx_bytes <= a_rx_bytes + 32'd8;
                if (a_rx_tlast) a_rx_frames <= a_rx_frames + 32'd1;
            end
            if (a_tx_tvalid & a_tx_tready) begin
                a_tx_bytes <= a_tx_bytes + 32'd8;
                if (a_tx_tlast) a_tx_frames <= a_tx_frames + 32'd1;
            end
        end
    end

    always @(posedge clk_b or negedge rst_b_n) begin
        if (!rst_b_n) begin
            b_rx_frames <= 0; b_rx_bytes <= 0; b_tx_frames <= 0; b_tx_bytes <= 0; b_tick <= 0;
        end
        else begin
            b_tick <= b_tick + 32'd1;
            if (b_rx_tvalid) begin
                b_rx_bytes <= b_rx_bytes + 32'd8;
                if (b_rx_tlast) b_rx_frames <= b_rx_frames + 32'd1;
            end
            if (b_tx_tvalid & b_tx_tready) begin
                b_tx_bytes <= b_tx_bytes + 32'd8;
                if (b_tx_tlast) b_tx_frames <= b_tx_frames + 32'd1;
            end
        end
    end

    always @(posedge clk_c or negedge rst_c_n) begin
        if (!rst_c_n) begin
            c_rx_frames <= 0; c_rx_bytes <= 0; c_tx_frames <= 0; c_tx_bytes <= 0; c_tick_c <= 0;
        end
        else begin
            c_tick_c <= c_tick_c + 32'd1;
            if (c_rx_tvalid) begin
                c_rx_bytes <= c_rx_bytes + 32'd8;
                if (c_rx_tlast) c_rx_frames <= c_rx_frames + 32'd1;
            end
            if (c_tx_tvalid & c_tx_tready) begin
                c_tx_bytes <= c_tx_bytes + 32'd8;
                if (c_tx_tlast) c_tx_frames <= c_tx_frames + 32'd1;
            end
        end
    end

    always @(posedge clk_mac or negedge rst_mac_n) begin
        if (!rst_mac_n) begin
            m_ge_rx_frames <= 0; m_ge_rx_bytes <= 0; m_ge_rx_bad <= 0; m_ge_drop_dst <= 0;
            m_ge_drop_struct <= 0; m_ge_drop_space <= 0; m_ack_fwd <= 0;
            m_ge_tx_frames <= 0; m_ge_tx_bytes <= 0;
            m_ge_tx_uf <= 0; m_tick <= 0;
        end
        else begin
            m_tick <= m_tick + 32'd1;
            if (mac_rx_valid) begin
                m_ge_rx_bytes <= m_ge_rx_bytes + 32'd1;
                if (rx_sop) m_ge_rx_frames <= m_ge_rx_frames + 32'd1;
                if (rx_eop & mac_rx_user) m_ge_rx_bad <= m_ge_rx_bad + 32'd1;
            end
            if (ext_m_valid & ext_m_sop) begin
                if (!dst_ok)        m_ge_drop_dst   <= m_ge_drop_dst   + 32'd1;
                else if (!space_ok) m_ge_drop_space <= m_ge_drop_space + 32'd1;
                else                m_ack_fwd       <= m_ack_fwd       + 32'd1;
            end
            if (mac_tx_valid & mac_tx_ready) begin
                m_ge_tx_bytes <= m_ge_tx_bytes + 32'd1;
                if (mac_tx_last) m_ge_tx_frames <= m_ge_tx_frames + 32'd1;
            end
            if (mac_tx_underflow) m_ge_tx_uf <= m_ge_tx_uf + 32'd1;
            if (ext_o_drop)       m_ge_drop_struct <= m_ge_drop_struct + 32'd1;
        end
    end

    // =========================================================================
    // 观测打包：每 probe = 32 bit
    // =========================================================================
    wire [31:0] st_a = {24'd0, 3'd0, a_pll_lock, a_soft_err, a_hard_err, a_lane_up, a_link_up};
    wire [31:0] st_b = {24'd0, 3'd0, b_pll_lock, b_soft_err, b_hard_err, b_lane_up, b_link_up};
    wire [31:0] st_c = {24'd0, 3'd0, c_pll_lock, c_soft_err, c_hard_err, c_lane_up, c_link_up};
    wire [31:0] st_m = {24'd0, 4'd0, c_pll_lock, c_link_up, b_link_up, a_link_up};

    assign sts_a = {a_tick, a_rx_frames, a_rx_bytes, a_tx_frames, a_tx_bytes,
                    a2b_drop_frames, b2a_flush_frames, st_a};
    assign sts_b = {b_tick, b_rx_frames, b_rx_bytes, b_tx_frames, b_tx_bytes,
                    b2a_drop_frames, a2b_flush_frames, st_b};
    assign sts_c = {c_tick_c, c_rx_frames, c_rx_bytes, c_tx_frames, c_tx_bytes,
                    c2m_drop_frames, 32'd0, st_c};
    // c2m_flush_frames is driven by the FIFO read side in clk_mac.
    assign sts_mac = {c2m_flush_frames, m_tick, m_ge_rx_frames, m_ge_rx_bytes, m_ge_rx_bad,
                      m_ge_drop_dst, m_ge_drop_struct, m_ge_drop_space,
                      m_ack_fwd, m_ge_tx_frames, m_ge_tx_bytes};

    assign led_link = a_link_up & b_link_up & c_link_up;
    assign led_act  = m_ge_tx_frames[8] | m_ge_rx_frames[8];

endmodule
