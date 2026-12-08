//=============================================================================
// relay3_top.v — prj15 v2.0 中继板 B 顶层（三光口 + GE1，常开固定转发）
//-----------------------------------------------------------------------------
// 基线：EIF commit cbfd3045（D-fix 共同 RTL）的 prj13 双光口结构
//       + 第三核 aurora_64b66b_2（SFPC = GT X1Y10，与 A/B 同 quad X1Y2）
//       + prj14 r2 已验证的 GE1 MAC（vendor axis_gmii_rx/tx）
//
// 光口映射（官方 55 号 XDC + KU_IO.xdc 双证，见 xdc/relay3_board.xdc 注释）：
//   SFPA = X1Y11（tx_disable AF12 / rs0 AF13 / rs1 AE13）  ← 对源板 A，L1
//   SFPB = X1Y9 （tx_disable AH12 / rs0 AH11 / rs1 AG11）  ← L2 出
//   SFPC = X1Y10（tx_disable J25  / rs0 M26  / rs1 M25 ）  ← L2 回（外接光纤）
//   三个核共享 MGTREFCLK1_226（T6/T5，156.25 MHz）与同一个 GT_COMMON
//   —— 一个 quad 只允许一个 GT_COMMON（PITFALLS #6）。
//
// 时钟域：clk_init(100M) / clk_mac(GE1 RGMII 125M) / clk_a / clk_b / clk_c
//         （三个 Aurora user_clk，各自 MMCM 从 txoutclk 派生）
//
// 观测：4 个 VIO（每域一个，避免把计数器跨域搬动），probe 定义见
//       docs/VERIFY_prj15_vio.md；LTX 与 bit 同次构建成对交付。
//=============================================================================
`timescale 1ns / 1ps

module relay3_top #(
    parameter [47:0] BOARD_MAC = 48'h02_00_00_00_0B_01,
    parameter [31:0] PEER_IP   = {8'd10, 8'd10, 8'd0, 8'd1},
    parameter [47:0] PC_MAC    = 48'hA8_2B_DD_76_DF_A2
) (
    // ---- 板载 100 MHz 差分（AK17/AK16）----
    input  wire        init_clk_p,
    input  wire        init_clk_n,
    input  wire        sys_rst_n,       // AC34，低有效
    input  wire        key,             // Y30（本版未用，保留引脚）

    // ---- GE1 RGMII（YT8531）----
    input  wire        eth_rxc,
    input  wire [3:0]  eth_rxd,
    input  wire        eth_rx_ctl,
    output wire        eth_txc,
    output wire [3:0]  eth_txd,
    output wire        eth_tx_ctl,
    output wire        eth_rst_n,

    // ---- SFPA 控制脚 ----
    output wire        sfp_tx_disable,
    output wire        sfp_rs0,
    output wire        sfp_rs1,
    // ---- SFPB 控制脚 ----
    output wire        sfpb_tx_disable,
    output wire        sfpb_rs0,
    output wire        sfpb_rs1,
    // ---- SFPC 控制脚 ----
    output wire        sfpc_tx_disable,
    output wire        sfpc_rs0,
    output wire        sfpc_rs1,

    // ---- GT 参考时钟（MGTREFCLK1_226 = T6/T5）----
    input  wire        gt_refclk_p,
    input  wire        gt_refclk_n,

    // ---- SFPA 串行 ----
    input  wire        sfp_rx_p,
    input  wire        sfp_rx_n,
    output wire        sfp_tx_p,
    output wire        sfp_tx_n,
    // ---- SFPB 串行 ----
    input  wire        sfpb_rx_p,
    input  wire        sfpb_rx_n,
    output wire        sfpb_tx_p,
    output wire        sfpb_tx_n,
    // ---- SFPC 串行 ----
    input  wire        sfpc_rx_p,
    input  wire        sfpc_rx_n,
    output wire        sfpc_tx_p,
    output wire        sfpc_tx_n,

    // ---- 观测 ----
    output wire        led_link,
    output wire        led_loop
);

    // =========================================================================
    // 时钟
    // =========================================================================
    wire clk_init_ibuf, clk_init;
    wire clk_mac;
    wire clk_a, clk_b, clk_c;

    IBUFDS u_ibuf_init (
        .I(init_clk_p), .IB(init_clk_n), .O(clk_init_ibuf)
    );
    BUFG u_bufg_init (.I(clk_init_ibuf), .O(clk_init));

    // =========================================================================
    // 复位 / PMA_INIT（prj13 D-fix 同款）
    // =========================================================================
    (* ASYNC_REG = "TRUE" *) reg [2:0] rst_sync;
    always @(posedge clk_init or negedge sys_rst_n) begin
        if (!sys_rst_n) rst_sync <= 3'b000;
        else            rst_sync <= {rst_sync[1:0], 1'b1};
    end
    wire reset_pb = ~rst_sync[2];

    reg [127:0] pma_init_stage = {128{1'b1}};
    always @(posedge clk_init) begin
        pma_init_stage <= {pma_init_stage[126:0], 1'b0};
    end
    wire pma_init = pma_init_stage[127];

    // =========================================================================
    // GE1 RGMII（prj13 D-fix 的 rgmii_rx_fix2 + rgmii_tx + gmii_to_rgmii）
    // =========================================================================
    wire [7:0] gmii_rxd, gmii_txd;
    wire       gmii_rx_dv, gmii_rx_er, gmii_tx_en, gmii_tx_er;
    wire       gmii_tx_clk_unused;

    gmii_to_rgmii u_gmii_to_rgmii (
        .gmii_rx_clk  (clk_mac),
        .gmii_rx_dv   (gmii_rx_dv),
        .gmii_rxd     (gmii_rxd),
        .gmii_tx_clk  (gmii_tx_clk_unused),
        .gmii_tx_en   (gmii_tx_en),
        .gmii_txd     (gmii_txd),
        .rgmii_rxc    (eth_rxc),
        .rgmii_rx_ctl (eth_rx_ctl),
        .rgmii_rxd    (eth_rxd),
        .rgmii_txc    (eth_txc),
        .rgmii_tx_ctl (eth_tx_ctl),
        .rgmii_txd    (eth_txd)
    );

    assign gmii_rx_er = 1'b0;   // RGMII 无独立 rx_er，错误由 ctl 编码（vendor MAC 自处理）

    // =========================================================================
    // Aurora 三核（共享逻辑支撑）
    // =========================================================================
    // ---- 共享资源（来自 core0 的 _support_ext）----
    wire        sh_refclk, sh_qpllclk, sh_qpllrefclk, sh_qplllock, sh_qpllrefclklost;
    wire        b_qpllreset, c_qpllreset;

    wire [63:0] a_rx_tdata, a_tx_tdata;
    wire [7:0]  a_rx_tkeep, a_tx_tkeep;
    wire        a_rx_tlast, a_tx_tlast, a_rx_tvalid, a_tx_tvalid, a_tx_tready;
    wire        a_channel_up, a_lane_up, a_hard_err, a_soft_err, a_pll_lock;
    wire        a_sys_reset, a_link_reset, a_mmcm_nl, a_bufg_clr, a_txoutclk;
    wire [31:0] a_drp_rdata;
    wire [1:0]  a_drp_bresp, a_drp_rresp;
    wire        a_drp_awready, a_drp_wready, a_drp_bvalid, a_drp_arready, a_drp_rvalid;

    wire [63:0] b_rx_tdata, b_tx_tdata;
    wire [7:0]  b_rx_tkeep, b_tx_tkeep;
    wire        b_rx_tlast, b_tx_tlast, b_rx_tvalid, b_tx_tvalid, b_tx_tready;
    wire        b_channel_up, b_lane_up, b_hard_err, b_soft_err, b_pll_lock;
    wire        b_sys_reset;

    wire [63:0] c_rx_tdata, c_tx_tdata;
    wire [7:0]  c_rx_tkeep, c_tx_tkeep;
    wire        c_rx_tlast, c_tx_tlast, c_rx_tvalid, c_tx_tvalid, c_tx_tready;
    wire        c_channel_up, c_lane_up, c_hard_err, c_soft_err, c_pll_lock;
    wire        c_sys_reset;

    aurora_64b66b_0_support_ext u_aurora_a (
        .s_axi_tx_tdata  (a_tx_tdata ),
        .s_axi_tx_tlast  (a_tx_tlast ),
        .s_axi_tx_tkeep  (a_tx_tkeep ),
        .s_axi_tx_tvalid (a_tx_tvalid),
        .s_axi_tx_tready (a_tx_tready),
        .m_axi_rx_tdata  (a_rx_tdata ),
        .m_axi_rx_tlast  (a_rx_tlast ),
        .m_axi_rx_tkeep  (a_rx_tkeep ),
        .m_axi_rx_tvalid (a_rx_tvalid),
        .rxp (sfp_rx_p),
        .rxn (sfp_rx_n),
        .txp (sfp_tx_p),
        .txn (sfp_tx_n),
        .gt_refclk1_p (gt_refclk_p),
        .gt_refclk1_n (gt_refclk_n),
        .hard_err   (a_hard_err  ),
        .soft_err   (a_soft_err  ),
        .channel_up (a_channel_up),
        .lane_up    (a_lane_up   ),
        .user_clk_out (clk_a),
        .sync_clk_out (),
        .reset_pb     (reset_pb),
        .gt_rxcdrovrden_in (1'b0),
        .power_down   (1'b0),
        .loopback     (3'b000),
        .pma_init     (pma_init),
        .gt_pll_lock  (a_pll_lock),
        .s_axi_awaddr  (32'd0), .s_axi_awvalid (1'b0), .s_axi_awready (a_drp_awready),
        .s_axi_wdata   (32'd0), .s_axi_wstrb   (4'd0), .s_axi_wvalid  (1'b0),
        .s_axi_wready  (a_drp_wready),
        .s_axi_bvalid  (a_drp_bvalid), .s_axi_bresp (a_drp_bresp), .s_axi_bready (1'b1),
        .s_axi_araddr  (32'd0), .s_axi_arvalid (1'b0), .s_axi_arready (a_drp_arready),
        .s_axi_rdata   (a_drp_rdata), .s_axi_rvalid (a_drp_rvalid), .s_axi_rresp (a_drp_rresp),
        .s_axi_rready  (1'b1),
        .init_clk      (clk_init),
        .link_reset_out      (a_link_reset),
        .mmcm_not_locked_out (a_mmcm_nl),
        .bufg_gt_clr_out     (a_bufg_clr),
        .sys_reset_out       (a_sys_reset),
        .tx_out_clk          (a_txoutclk),
        .refclk1_out                 (sh_refclk),
        .gt_qpllclk_quad1_out        (sh_qpllclk),
        .gt_qpllrefclk_quad1_out     (sh_qpllrefclk),
        .gt_qplllock_quad1_out       (sh_qplllock),
        .gt_qpllrefclklost_quad1_out (sh_qpllrefclklost),
        .ext_qpllreset_in            (b_qpllreset | c_qpllreset)
    );

    aurora_64b66b_1_support_shared u_aurora_b (
        .s_axi_tx_tdata  (b_tx_tdata ),
        .s_axi_tx_tkeep  (b_tx_tkeep ),
        .s_axi_tx_tlast  (b_tx_tlast ),
        .s_axi_tx_tvalid (b_tx_tvalid),
        .s_axi_tx_tready (b_tx_tready),
        .m_axi_rx_tdata  (b_rx_tdata ),
        .m_axi_rx_tkeep  (b_rx_tkeep ),
        .m_axi_rx_tlast  (b_rx_tlast ),
        .m_axi_rx_tvalid (b_rx_tvalid),
        .rxp (sfpb_rx_p), .rxn (sfpb_rx_n),
        .txp (sfpb_tx_p), .txn (sfpb_tx_n),
        .hard_err   (b_hard_err  ),
        .soft_err   (b_soft_err  ),
        .channel_up (b_channel_up),
        .lane_up    (b_lane_up   ),
        .user_clk_out (clk_b),
        .sync_clk_out (),
        .reset_pb     (reset_pb),
        .loopback     (3'b000),
        .pma_init     (pma_init),
        .init_clk     (clk_init),
        .gt_pll_lock  (b_pll_lock),
        .refclk1_shared           (sh_refclk),
        .gt_qpllclk_shared        (sh_qpllclk),
        .gt_qpllrefclk_shared     (sh_qpllrefclk),
        .gt_qplllock_shared       (sh_qplllock),
        .gt_qpllrefclklost_shared (sh_qpllrefclklost),
        .gt_to_common_qpllreset_out (b_qpllreset)
    );

    aurora_64b66b_2_support_shared u_aurora_c (
        .s_axi_tx_tdata  (c_tx_tdata ),
        .s_axi_tx_tkeep  (c_tx_tkeep ),
        .s_axi_tx_tlast  (c_tx_tlast ),
        .s_axi_tx_tvalid (c_tx_tvalid),
        .s_axi_tx_tready (c_tx_tready),
        .m_axi_rx_tdata  (c_rx_tdata ),
        .m_axi_rx_tkeep  (c_rx_tkeep ),
        .m_axi_rx_tlast  (c_rx_tlast ),
        .m_axi_rx_tvalid (c_rx_tvalid),
        .rxp (sfpc_rx_p), .rxn (sfpc_rx_n),
        .txp (sfpc_tx_p), .txn (sfpc_tx_n),
        .hard_err   (c_hard_err  ),
        .soft_err   (c_soft_err  ),
        .channel_up (c_channel_up),
        .lane_up    (c_lane_up   ),
        .user_clk_out (clk_c),
        .sync_clk_out (),
        .reset_pb     (reset_pb),
        .loopback     (3'b000),
        .pma_init     (pma_init),
        .init_clk     (clk_init),
        .gt_pll_lock  (c_pll_lock),
        .refclk1_shared           (sh_refclk),
        .gt_qpllclk_shared        (sh_qpllclk),
        .gt_qpllrefclk_shared     (sh_qpllrefclk),
        .gt_qplllock_shared       (sh_qplllock),
        .gt_qpllrefclklost_shared (sh_qpllrefclklost),
        .gt_to_common_qpllreset_out (c_qpllreset)
    );

    // =========================================================================
    // 各域复位（异步拉低、同步释放）
    // -------------------------------------------------------------------------
    // **只用 sys_rst_n**，不把各 Aurora 核的 sys_reset_out 并进来：三个核的
    // sys_reset_out 会在不同时刻脉冲，若各自复位自己一侧的异步 FIFO，指针会
    // 失步（PITFALLS #12 同族）。数据面的链路抖动由 relay3_beat_fifo 的 flush
    // drain 处理，不用复位。
    // =========================================================================
    (* ASYNC_REG = "TRUE" *) reg [1:0] rst_a_sync, rst_b_sync, rst_c_sync, rst_mac_sync;
    always @(posedge clk_a or negedge sys_rst_n)
        if (!sys_rst_n) rst_a_sync <= 2'b00; else rst_a_sync <= {rst_a_sync[0], 1'b1};
    always @(posedge clk_b or negedge sys_rst_n)
        if (!sys_rst_n) rst_b_sync <= 2'b00; else rst_b_sync <= {rst_b_sync[0], 1'b1};
    always @(posedge clk_c or negedge sys_rst_n)
        if (!sys_rst_n) rst_c_sync <= 2'b00; else rst_c_sync <= {rst_c_sync[0], 1'b1};
    always @(posedge clk_mac or negedge sys_rst_n)
        if (!sys_rst_n) rst_mac_sync <= 2'b00; else rst_mac_sync <= {rst_mac_sync[0], 1'b1};

    wire rst_a_n = rst_a_sync[1];
    wire rst_b_n = rst_b_sync[1];
    wire rst_c_n = rst_c_sync[1];
    wire rst_mac_n = rst_mac_sync[1];

    // =========================================================================
    // 数据面
    // =========================================================================
    wire [255:0] sts_a, sts_b, sts_c;
    wire [351:0] sts_mac;

    relay3_core #(
        .BOARD_MAC (BOARD_MAC),
        .PEER_IP   (PEER_IP),
        .PC_MAC    (PC_MAC)
    ) u_core (
        .clk_mac   (clk_mac),   .rst_mac_n (rst_mac_n),
        .clk_a     (clk_a),     .rst_a_n   (rst_a_n),
        .clk_b     (clk_b),     .rst_b_n   (rst_b_n),
        .clk_c     (clk_c),     .rst_c_n   (rst_c_n),
        .gmii_rxd  (gmii_rxd),  .gmii_rx_dv (gmii_rx_dv), .gmii_rx_er (gmii_rx_er),
        .gmii_txd  (gmii_txd),  .gmii_tx_en (gmii_tx_en), .gmii_tx_er (gmii_tx_er),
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
        .a_link_up (a_channel_up), .a_lane_up (a_lane_up), .a_hard_err (a_hard_err),
        .a_soft_err (a_soft_err), .a_pll_lock (a_pll_lock),
        .b_link_up (b_channel_up), .b_lane_up (b_lane_up), .b_hard_err (b_hard_err),
        .b_soft_err (b_soft_err), .b_pll_lock (b_pll_lock),
        .c_link_up (c_channel_up), .c_lane_up (c_lane_up), .c_hard_err (c_hard_err),
        .c_soft_err (c_soft_err), .c_pll_lock (c_pll_lock),
        .sts_a (sts_a), .sts_b (sts_b), .sts_c (sts_c), .sts_mac (sts_mac),
        .led_link (led_link), .led_act (led_loop)
    );

    // =========================================================================
    // VIO：每域一个（不把计数器跨域搬动）
    // =========================================================================
    vio_a u_vio_a (
        .clk (clk_a),
        .probe_in0 (sts_a[0*32 +: 32]), .probe_in1 (sts_a[1*32 +: 32]),
        .probe_in2 (sts_a[2*32 +: 32]), .probe_in3 (sts_a[3*32 +: 32]),
        .probe_in4 (sts_a[4*32 +: 32]), .probe_in5 (sts_a[5*32 +: 32]),
        .probe_in6 (sts_a[6*32 +: 32]), .probe_in7 (sts_a[7*32 +: 32])
    );

    vio_b u_vio_b (
        .clk (clk_b),
        .probe_in0 (sts_b[0*32 +: 32]), .probe_in1 (sts_b[1*32 +: 32]),
        .probe_in2 (sts_b[2*32 +: 32]), .probe_in3 (sts_b[3*32 +: 32]),
        .probe_in4 (sts_b[4*32 +: 32]), .probe_in5 (sts_b[5*32 +: 32]),
        .probe_in6 (sts_b[6*32 +: 32]), .probe_in7 (sts_b[7*32 +: 32])
    );

    vio_c u_vio_c (
        .clk (clk_c),
        .probe_in0 (sts_c[0*32 +: 32]), .probe_in1 (sts_c[1*32 +: 32]),
        .probe_in2 (sts_c[2*32 +: 32]), .probe_in3 (sts_c[3*32 +: 32]),
        .probe_in4 (sts_c[4*32 +: 32]), .probe_in5 (sts_c[5*32 +: 32]),
        .probe_in6 (sts_c[6*32 +: 32]), .probe_in7 (sts_c[7*32 +: 32])
    );

    vio_mac u_vio_mac (
        .clk (clk_mac),
        .probe_in0 (sts_mac[0*32 +: 32]), .probe_in1 (sts_mac[1*32 +: 32]),
        .probe_in2 (sts_mac[2*32 +: 32]), .probe_in3 (sts_mac[3*32 +: 32]),
        .probe_in4 (sts_mac[4*32 +: 32]), .probe_in5 (sts_mac[5*32 +: 32]),
        .probe_in6 (sts_mac[6*32 +: 32]), .probe_in7 (sts_mac[7*32 +: 32]),
        .probe_in8 (sts_mac[8*32 +: 32]), .probe_in9 (sts_mac[9*32 +: 32]),
        .probe_in10 (sts_mac[10*32 +: 32])
    );

    // =========================================================================
    // 固定电平 / 未用
    // =========================================================================
    assign eth_rst_n      = sys_rst_n;
    assign sfp_tx_disable = 1'b0;
    assign sfp_rs0        = 1'b1;
    assign sfp_rs1        = 1'b1;
    assign sfpb_tx_disable= 1'b0;
    assign sfpb_rs0       = 1'b1;
    assign sfpb_rs1       = 1'b1;
    assign sfpc_tx_disable= 1'b0;
    assign sfpc_rs0       = 1'b1;
    assign sfpc_rs1       = 1'b1;

endmodule
