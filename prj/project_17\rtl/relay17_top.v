// =============================================================================
// relay17_top.v -- prj17 顶层：PC2 物理板 A（逻辑中继板 B / G2）
// -----------------------------------------------------------------------------
// 正向：SFPA RX → 异步 FIFO → DDR4 帧槽（写引擎）→ 描述符 FIFO → 门控读引擎
//       → 异步 FIFO → SFPB TX →（外部 L2 光纤）→ SFPC RX → 出口 FIFO → GE1 TX
// 反向：PC2 → GE1 RX → IPv4 提取 → 打包 → 异步 FIFO → SFPC TX →（L2）→ SFPB RX
//       → 异步 FIFO → SFPA TX →（L1）→ 源板
// 结构隔离：SFPC RX 只驱动 GE1 TX；RTL 中不存在 SFPC RX → DDR 的路径。
// 域：clk_100m / user_clk_a,b,c / clk_mac(eth_rxc) / ui_clk(MIG)。跨域只用 XPM。
// 本文件所有 net 在文件头集中声明，避免隐式线网宽度错误。
// =============================================================================
`timescale 1ns / 1ps

module relay17_top #(
    parameter [47:0] BOARD_MAC = 48'h02_00_00_00_0B_01,
    parameter [47:0] HOST_MAC  = 48'hA8_2B_DD_76_DF_A2
) (
    input  wire        init_clk_p,
    input  wire        init_clk_n,
    input  wire        sys_rst_n,
    input  wire        uart_rxd,
    output wire        uart_txd,

    input  wire        eth_rxc,
    input  wire [3:0]  eth_rxd,
    input  wire        eth_rx_ctl,
    output wire        eth_txc,
    output wire [3:0]  eth_txd,
    output wire        eth_tx_ctl,
    output wire        eth_rst_n,

    output wire        sfpa_tx_disable,
    output wire        sfpa_rs0,
    output wire        sfpa_rs1,
    output wire        sfpb_tx_disable,
    output wire        sfpb_rs0,
    output wire        sfpb_rs1,
    output wire        sfpc_tx_disable,
    output wire        sfpc_rs0,
    output wire        sfpc_rs1,

    input  wire        gt_refclk_p,
    input  wire        gt_refclk_n,
    input  wire        sfpa_rx_p,
    input  wire        sfpa_rx_n,
    output wire        sfpa_tx_p,
    output wire        sfpa_tx_n,
    input  wire        sfpb_rx_p,
    input  wire        sfpb_rx_n,
    output wire        sfpb_tx_p,
    output wire        sfpb_tx_n,
    input  wire        sfpc_rx_p,
    input  wire        sfpc_rx_n,
    output wire        sfpc_tx_p,
    output wire        sfpc_tx_n,

    output wire [16:0] c0_ddr4_adr,
    output wire [1:0]  c0_ddr4_ba,
    output wire [0:0]  c0_ddr4_bg,
    output wire [0:0]  c0_ddr4_cke,
    output wire [0:0]  c0_ddr4_odt,
    output wire [0:0]  c0_ddr4_cs_n,
    output wire [0:0]  c0_ddr4_ck_t,
    output wire [0:0]  c0_ddr4_ck_c,
    output wire        c0_ddr4_act_n,
    output wire        c0_ddr4_reset_n,
    inout  wire [63:0] c0_ddr4_dq,
    inout  wire [7:0]  c0_ddr4_dqs_t,
    inout  wire [7:0]  c0_ddr4_dqs_c,
    output wire [7:0]  c0_ddr4_dm_dbi_n,

    output wire        led_link,
    output wire        led_loop
);

    // =========================================================================
    // A. 全部内部 net 声明
    // =========================================================================
    // A.1 时钟 / 复位
    wire        clk_100m_i;
    wire        clk_100m;
    wire        clk_a, clk_b, clk_c, clk_mac;
    reg  [2:0]  rst_sync;
    reg  [127:0] pma_init_stage;
    wire        reset_pb, pma_init;
    reg  [1:0]  rst_a_sync, rst_b_sync, rst_c_sync, rst_mac_sync;
    wire        rst_a_n, rst_b_n, rst_c_n, rst_mac_n;
    reg  [1:0]  rst_uia_sync, rst_uib_sync;

    // A.2 Aurora A (SFPA)
    wire [63:0] a_rx_tdata;
    wire [7:0]  a_rx_tkeep;
    wire        a_rx_tlast, a_rx_tvalid;
    wire [63:0] a_tx_tdata;
    wire [7:0]  a_tx_tkeep;
    wire        a_tx_tlast, a_tx_tvalid, a_tx_tready;
    wire        a_ch_up, a_lane_up, a_hard_err, a_soft_err;

    // A.3 Aurora B (SFPB)
    wire [63:0] b_rx_tdata;
    wire [7:0]  b_rx_tkeep;
    wire        b_rx_tlast, b_rx_tvalid;
    wire [63:0] b_tx_tdata;
    wire [7:0]  b_tx_tkeep;
    wire        b_tx_tlast, b_tx_tvalid, b_tx_tready;
    wire        b_ch_up, b_lane_up, b_hard_err, b_soft_err;

    // A.4 Aurora C (SFPC)
    wire [63:0] c_rx_tdata;
    wire [7:0]  c_rx_tkeep;
    wire        c_rx_tlast, c_rx_tvalid;
    wire [63:0] c_tx_tdata;
    wire [7:0]  c_tx_tkeep;
    wire        c_tx_tlast, c_tx_tvalid, c_tx_tready;
    wire        c_ch_up, c_lane_up, c_hard_err, c_soft_err;

    // A.5 GT 共享资源
    wire        refclk1_shared;
    wire        sh_qpllclk, sh_qpllrefclk, sh_qplllock, sh_qpllrefclklost;
    wire        b_qpllreset, c_qpllreset, ext_qpllreset;

    // A.6 MIG / DDR
    wire        ui_clk, ui_sync_rst, calib_done;
    wire        ui_rst_n, mig_sys_rst, ui_eng_rstn;
    wire [3:0]  wr_awid;
    wire [31:0] wr_awaddr;
    wire [7:0]  wr_awlen;
    wire [2:0]  wr_awsize;
    wire [1:0]  wr_awburst;
    wire [0:0]  wr_awlock;
    wire [3:0]  wr_awcache;
    wire [2:0]  wr_awprot;
    wire [3:0]  wr_awqos;
    wire        wr_awvalid, wr_awready;
    wire [511:0] wr_wdata;
    wire [63:0] wr_wstrb;
    wire        wr_wlast, wr_wvalid, wr_wready;
    wire [3:0]  wr_bid;
    wire [1:0]  wr_bresp;
    wire        wr_bvalid, wr_bready;
    wire [3:0]  rd_arid;
    wire [31:0] rd_araddr;
    wire [7:0]  rd_arlen;
    wire [2:0]  rd_arsize;
    wire [1:0]  rd_arburst;
    wire [0:0]  rd_arlock;
    wire [3:0]  rd_arcache;
    wire [2:0]  rd_arprot;
    wire [3:0]  rd_arqos;
    wire        rd_arvalid, rd_arready;
    wire [511:0] rd_rdata;
    wire [1:0]  rd_rresp;
    wire        rd_rlast, rd_rvalid, rd_rready;

    // A.7 控制面
    wire [31:0] cfg_open_ms, cfg_budget_ticks, cfg_guard_ticks;
    wire [15:0] cfg_run_id, cfg_txn_id;
    wire [1:0]  cfg_policy;
    wire [11:0] cfg_data_frames;
    wire [31:0] cfg_arm_bytes, cfg_cmd_id;
    wire        cfg_scope;
    wire        cfg_arm_pulse, cfg_open_pulse, cfg_close_pulse, cfg_reset_pulse, cfg_clear_pulse;
    wire [31:0] dbg_status0, dbg_status1;
    wire        evt_push;
    wire [7:0]  evt_type;
    wire [23:0] evt_param;
    wire [31:0] evt_tick;
    wire [127:0] snap_ui_cnt, snap_ui_sta, snap_g_cnt, snap_g_sta;

    // A.8 正向数据面
    wire [72:0] ddr_in_dout;
    wire        ddr_in_empty, ddr_in_full, ddr_in_rd_en, ddr_in_wr;
    wire        wr_alloc_req, wr_alloc_ok, wr_reclaim_valid;
    wire [7:0]  wr_alloc_slot, wr_reclaim_slot;
    wire        wr_desc_valid, wr_desc_ready;
    wire [95:0] wr_desc_data;
    wire [31:0] wr_cnt_frames, wr_cnt_drops, wr_cnt_bresp, wr_cnt_bytes, wr_cnt_keep;
    wire        wr_busy;
    wire [15:0] pool_free, pool_peak;
    wire [31:0] pool_frames, pool_reclaimed;
    wire        rd_reclaim_valid;
    wire [7:0]  rd_reclaim_slot;
    wire        descfifo_empty, descfifo_full, rd_desc_ready;
    wire        desc_avail_b;      // "descriptor available" level from ui_clk (xpm_cdc_single)
    // Four slow status bits must be 2FF-synchronised before entering the control
    // domain: wiring them directly puts an asynchronous path into init_clk setup
    // analysis (measured worst path was -0.099 ns calib_done -> s_axi_rdata).
    wire        calib_done_100m, link_a_100m, link_b_100m, link_c_100m;

    wire [95:0] descfifo_dout;
    wire        rd_start_req, rd_start_ack;
    wire [31:0] rd_cnt_frames, rd_cnt_bytes, rd_cnt_err;
    wire [63:0] rd_o_tdata;
    wire [7:0]  rd_o_tkeep;
    wire        rd_o_tlast, rd_o_tvalid, rd_o_tready;
    wire        rd_busy;
    wire [72:0] out_dout;
    wire        out_empty, out_full, out_rd_en;
    wire [63:0] out_tdata;
    wire [7:0]  out_tkeep;
    wire        out_tlast;
    wire        open_pulse_b, close_pulse_b, reset_pulse_b, clear_pulse_b;
    wire        cfg_reset_pulse_sync_ui;
    wire        gate_start_permit, gate_permit_ack;
    wire [31:0] gate_remain, gate_tick_now, gate_applied_tick;
    wire [31:0] gate_cnt_open, gate_cnt_close, gate_cnt_viol, gate_cnt_rej;
    wire        gate_active, gate_applied_valid;
    reg         tx_in_flight;
    wire        tx_idle;

    // A.9 反向 / 出口
    wire [72:0] ack_dout;
    wire        ack_empty, ack_full, ack_rd_en;
    wire [72:0] rev_dout;
    wire        rev_empty, rev_full, rev_rd_en;
    wire [72:0] outlet_dout;
    wire        outlet_empty, outlet_full, outlet_rd_en;

    // A.10 GE1
    wire [7:0]  gmii_rxd, gmii_txd;
    wire        gmii_rx_dv, gmii_rx_er, gmii_tx_en, gmii_tx_er, gmii_tx_clk;
    wire [7:0]  mac_rx_data, mac_tx_data;
    wire        mac_rx_valid, mac_rx_last, mac_rx_user;
    wire        mac_tx_valid, mac_tx_ready, mac_tx_last;
    wire        mac_rx_start, mac_rx_bad_frame, mac_rx_bad_fcs, mac_tx_start, mac_tx_underflow;
    // sop ????????????prj15 relay3_core.v:158-165 ?????
    reg         rx_in_frame;
    wire        rx_sop = mac_rx_valid & ~rx_in_frame;
    wire        rx_eop = mac_rx_valid & mac_rx_last;
    wire [7:0]  rxb_data;
    wire        rxb_valid, rxb_sop, rxb_eop, rxb_bad, rxb_ready;
    wire [31:0] rxb_frames, rxb_drop, rxb_bytes;
    wire        ext_s_ready, ext_s_valid;
    wire        ext_m_valid, ext_m_sop, ext_m_eop;
    wire [7:0]  ext_m_data;
    wire        ext_o_frame, ext_o_parse, ext_o_drop;
    wire [63:0] pack_tdata;
    wire [7:0]  pack_tkeep;
    wire        pack_tlast, pack_tvalid;
    wire [15:0] pack_frames;
    wire        pack_ovf;
    wire [7:0]  up_data;
    wire        up_valid, up_sop, up_eop, up_ready;
    wire [7:0]  rw_data;
    wire        rw_valid, rw_sop, rw_eop, rw_ready;
    reg         led_tog;

    // 事件边沿检测
    reg [31:0]  ev_open_d, ev_close_d, ev_viol_d, ev_rej_d, ev_drop_d, ev_tick_r;
    wire        ev_open_hit, ev_close_hit, ev_viol_hit, ev_rej_hit, ev_drop_hit;

    // FIFO 复位（各域复位按异步或）
    wire fifo_rst_in_a2ddr = ~(rst_a_n & ui_eng_rstn);
    wire fifo_rst_out      = ~(rst_b_n & ui_eng_rstn);
    wire fifo_rst_ack      = ~(rst_a_n & rst_b_n);
    wire fifo_rst_rev      = ~(rst_c_n & rst_mac_n);
    wire fifo_rst_outlet   = ~(rst_c_n & rst_mac_n);

    // =========================================================================
    // B. 时钟与复位
    // =========================================================================
    IBUFDS #(.IBUF_LOW_PWR("FALSE"), .IOSTANDARD("DIFF_HSTL_I_12")) u_ibuf_init (
        .O  (clk_100m_i),
        .I  (init_clk_p),
        .IB (init_clk_n)
    );
    BUFG u_bufg_init (.O (clk_100m), .I (clk_100m_i));

    always @(posedge clk_100m or negedge sys_rst_n) begin
        if (!sys_rst_n) rst_sync <= 3'b000;
        else            rst_sync <= {rst_sync[1:0], 1'b1};
    end
    assign reset_pb = ~rst_sync[2];

    always @(posedge clk_100m or negedge sys_rst_n) begin
        if (!sys_rst_n) pma_init_stage <= {128{1'b1}};
        else            pma_init_stage <= {pma_init_stage[126:0], 1'b0};
    end
    assign pma_init = pma_init_stage[127];

    always @(posedge clk_a or negedge sys_rst_n)
        if (!sys_rst_n) rst_a_sync <= 2'b00; else rst_a_sync <= {rst_a_sync[0], 1'b1};
    always @(posedge clk_b or negedge sys_rst_n)
        if (!sys_rst_n) rst_b_sync <= 2'b00; else rst_b_sync <= {rst_b_sync[0], 1'b1};
    always @(posedge clk_c or negedge sys_rst_n)
        if (!sys_rst_n) rst_c_sync <= 2'b00; else rst_c_sync <= {rst_c_sync[0], 1'b1};
    always @(posedge clk_mac or negedge sys_rst_n)
        if (!sys_rst_n) rst_mac_sync <= 2'b00; else rst_mac_sync <= {rst_mac_sync[0], 1'b1};

    assign rst_a_n   = rst_a_sync[1];
    assign rst_b_n   = rst_b_sync[1];
    assign rst_c_n   = rst_c_sync[1];
    assign rst_mac_n = rst_mac_sync[1];

    // =========================================================================
    // C. 三路 Aurora
    // =========================================================================
    assign ext_qpllreset = b_qpllreset | c_qpllreset;

    aurora_64b66b_0_support_ext u_aurora_a (
        .s_axi_tx_tdata         (a_tx_tdata),
        .s_axi_tx_tkeep         (a_tx_tkeep),
        .s_axi_tx_tlast         (a_tx_tlast),
        .s_axi_tx_tvalid        (a_tx_tvalid),
        .s_axi_tx_tready        (a_tx_tready),
        .m_axi_rx_tdata         (a_rx_tdata),
        .m_axi_rx_tkeep         (a_rx_tkeep),
        .m_axi_rx_tlast         (a_rx_tlast),
        .m_axi_rx_tvalid        (a_rx_tvalid),
        .rxp                    (sfpa_rx_p),
        .rxn                    (sfpa_rx_n),
        .txp                    (sfpa_tx_p),
        .txn                    (sfpa_tx_n),
        .hard_err               (a_hard_err),
        .soft_err               (a_soft_err),
        .channel_up             (a_ch_up),
        .lane_up                (a_lane_up),
        .user_clk_out           (clk_a),
        .sync_clk_out           (),
        .reset_pb               (reset_pb),
        .gt_rxcdrovrden_in      (1'b0),
        .power_down             (1'b0),
        .loopback               (3'b000),
        .pma_init               (pma_init),
        .s_axi_awaddr           (32'd0),
        .s_axi_araddr           (32'd0),
        .s_axi_wdata            (32'd0),
        .s_axi_wstrb            (4'd0),
        .s_axi_awvalid          (1'b0),
        .s_axi_rready           (1'b1),
        .s_axi_rdata            (),
        .s_axi_awready          (),
        .s_axi_wready           (),
        .s_axi_bvalid           (),
        .s_axi_bresp            (),
        .s_axi_rresp            (),
        .s_axi_bready           (1'b1),
        .s_axi_arready          (),
        .s_axi_rvalid           (),
        .s_axi_arvalid          (1'b0),
        .s_axi_wvalid           (1'b0),
        .init_clk               (clk_100m),
        .link_reset_out         (),
        .gt_pll_lock            (),
        .sys_reset_out          (),
        .gt_refclk1_p           (gt_refclk_p),
        .gt_refclk1_n           (gt_refclk_n),
        .bufg_gt_clr_out        (),
        .mmcm_not_locked_out    (),
        .tx_out_clk             (),
        .refclk1_out            (refclk1_shared),
        .gt_qpllclk_quad1_out   (sh_qpllclk),
        .gt_qpllrefclk_quad1_out(sh_qpllrefclk),
        .gt_qplllock_quad1_out  (sh_qplllock),
        .gt_qpllrefclklost_quad1_out (sh_qpllrefclklost),
        .ext_qpllreset_in       (ext_qpllreset)
    );

    aurora_64b66b_1_support_shared u_aurora_b (
        .s_axi_tx_tdata         (b_tx_tdata),
        .s_axi_tx_tkeep         (b_tx_tkeep),
        .s_axi_tx_tlast         (b_tx_tlast),
        .s_axi_tx_tvalid        (b_tx_tvalid),
        .s_axi_tx_tready        (b_tx_tready),
        .m_axi_rx_tdata         (b_rx_tdata),
        .m_axi_rx_tkeep         (b_rx_tkeep),
        .m_axi_rx_tlast         (b_rx_tlast),
        .m_axi_rx_tvalid        (b_rx_tvalid),
        .rxp                    (sfpb_rx_p),
        .rxn                    (sfpb_rx_n),
        .txp                    (sfpb_tx_p),
        .txn                    (sfpb_tx_n),
        .hard_err               (b_hard_err),
        .soft_err               (b_soft_err),
        .channel_up             (b_ch_up),
        .lane_up                (b_lane_up),
        .user_clk_out           (clk_b),
        .sync_clk_out           (),
        .reset_pb               (reset_pb),
        .loopback               (3'b000),
        .pma_init               (pma_init),
        .init_clk               (clk_100m),
        .gt_pll_lock            (),
        .refclk1_shared         (refclk1_shared),
        .gt_qpllclk_shared      (sh_qpllclk),
        .gt_qpllrefclk_shared   (sh_qpllrefclk),
        .gt_qplllock_shared     (sh_qplllock),
        .gt_qpllrefclklost_shared (sh_qpllrefclklost),
        .gt_to_common_qpllreset_out (b_qpllreset)
    );

    aurora_64b66b_2_support_shared u_aurora_c (
        .s_axi_tx_tdata         (c_tx_tdata),
        .s_axi_tx_tkeep         (c_tx_tkeep),
        .s_axi_tx_tlast         (c_tx_tlast),
        .s_axi_tx_tvalid        (c_tx_tvalid),
        .s_axi_tx_tready        (c_tx_tready),
        .m_axi_rx_tdata         (c_rx_tdata),
        .m_axi_rx_tkeep         (c_rx_tkeep),
        .m_axi_rx_tlast         (c_rx_tlast),
        .m_axi_rx_tvalid        (c_rx_tvalid),
        .rxp                    (sfpc_rx_p),
        .rxn                    (sfpc_rx_n),
        .txp                    (sfpc_tx_p),
        .txn                    (sfpc_tx_n),
        .hard_err               (c_hard_err),
        .soft_err               (c_soft_err),
        .channel_up             (c_ch_up),
        .lane_up                (c_lane_up),
        .user_clk_out           (clk_c),
        .sync_clk_out           (),
        .reset_pb               (reset_pb),
        .loopback               (3'b000),
        .pma_init               (pma_init),
        .init_clk               (clk_100m),
        .gt_pll_lock            (),
        .refclk1_shared         (refclk1_shared),
        .gt_qpllclk_shared      (sh_qpllclk),
        .gt_qpllrefclk_shared   (sh_qpllrefclk),
        .gt_qplllock_shared     (sh_qplllock),
        .gt_qpllrefclklost_shared (sh_qpllrefclklost),
        .gt_to_common_qpllreset_out (c_qpllreset)
    );

    // =========================================================================
    // D. DDR4 MIG
    // =========================================================================
    assign ui_rst_n     = ~ui_sync_rst;
    assign mig_sys_rst  = ~sys_rst_n;               // MIG sys_rst 高有效
    assign ui_eng_rstn  = ui_rst_n & calib_done;    // 校准前不发 AXI

    ddr4_0 u_ddr4 (
        .c0_sys_clk_i             (clk_100m),
        .sys_rst                  (mig_sys_rst),
        .c0_ddr4_aresetn          (ui_rst_n),
        .c0_ddr4_ui_clk           (ui_clk),
        .c0_ddr4_ui_clk_sync_rst  (ui_sync_rst),
        .c0_init_calib_complete   (calib_done),
        .c0_ddr4_adr              (c0_ddr4_adr),
        .c0_ddr4_ba               (c0_ddr4_ba),
        .c0_ddr4_bg               (c0_ddr4_bg),
        .c0_ddr4_cke              (c0_ddr4_cke),
        .c0_ddr4_odt              (c0_ddr4_odt),
        .c0_ddr4_cs_n             (c0_ddr4_cs_n),
        .c0_ddr4_ck_t             (c0_ddr4_ck_t),
        .c0_ddr4_ck_c             (c0_ddr4_ck_c),
        .c0_ddr4_act_n            (c0_ddr4_act_n),
        .c0_ddr4_reset_n          (c0_ddr4_reset_n),
        .c0_ddr4_dq               (c0_ddr4_dq),
        .c0_ddr4_dqs_t            (c0_ddr4_dqs_t),
        .c0_ddr4_dqs_c            (c0_ddr4_dqs_c),
        .c0_ddr4_dm_dbi_n         (c0_ddr4_dm_dbi_n),
        .c0_ddr4_s_axi_awid       (wr_awid),
        .c0_ddr4_s_axi_awaddr     (wr_awaddr),
        .c0_ddr4_s_axi_awlen      (wr_awlen),
        .c0_ddr4_s_axi_awsize     (wr_awsize),
        .c0_ddr4_s_axi_awburst    (wr_awburst),
        .c0_ddr4_s_axi_awlock     (wr_awlock),
        .c0_ddr4_s_axi_awcache    (wr_awcache),
        .c0_ddr4_s_axi_awprot     (wr_awprot),
        .c0_ddr4_s_axi_awqos      (wr_awqos),
        .c0_ddr4_s_axi_awvalid    (wr_awvalid),
        .c0_ddr4_s_axi_awready    (wr_awready),
        .c0_ddr4_s_axi_wdata      (wr_wdata),
        .c0_ddr4_s_axi_wstrb      (wr_wstrb),
        .c0_ddr4_s_axi_wlast      (wr_wlast),
        .c0_ddr4_s_axi_wvalid     (wr_wvalid),
        .c0_ddr4_s_axi_wready     (wr_wready),
        .c0_ddr4_s_axi_bid        (wr_bid),
        .c0_ddr4_s_axi_bresp      (wr_bresp),
        .c0_ddr4_s_axi_bvalid     (wr_bvalid),
        .c0_ddr4_s_axi_bready     (wr_bready),
        .c0_ddr4_s_axi_arid       (rd_arid),
        .c0_ddr4_s_axi_araddr     (rd_araddr),
        .c0_ddr4_s_axi_arlen      (rd_arlen),
        .c0_ddr4_s_axi_arsize     (rd_arsize),
        .c0_ddr4_s_axi_arburst    (rd_arburst),
        .c0_ddr4_s_axi_arlock     (rd_arlock),
        .c0_ddr4_s_axi_arcache    (rd_arcache),
        .c0_ddr4_s_axi_arprot     (rd_arprot),
        .c0_ddr4_s_axi_arqos      (rd_arqos),
        .c0_ddr4_s_axi_arvalid    (rd_arvalid),
        .c0_ddr4_s_axi_arready    (rd_arready),
        .c0_ddr4_s_axi_rdata      (rd_rdata),
        .c0_ddr4_s_axi_rresp      (rd_rresp),
        .c0_ddr4_s_axi_rlast      (rd_rlast),
        .c0_ddr4_s_axi_rvalid     (rd_rvalid),
        .c0_ddr4_s_axi_rready     (rd_rready)
    );

    // =========================================================================
    // E. 控制面：MicroBlaze BD（mb_ctrl 内含 Module Reference relay17_ctrl_axil）
    // =========================================================================
    mb_ctrl_wrapper u_mb_ctrl (
        .clk_100m         (clk_100m),
        .ext_reset_in     (reset_pb | pma_init),
        .uart_rxd         (uart_rxd),
        .uart_txd         (uart_txd),
        .cfg_open_ms      (cfg_open_ms),
        .cfg_budget_ticks (cfg_budget_ticks),
        .cfg_guard_ticks  (cfg_guard_ticks),
        .cfg_run_id       (cfg_run_id),
        .cfg_txn_id       (cfg_txn_id),
        .cfg_policy       (cfg_policy),
        .cfg_data_frames  (cfg_data_frames),
        .cfg_arm_bytes    (cfg_arm_bytes),
        .cfg_cmd_id       (cfg_cmd_id),
        .cfg_scope        (cfg_scope),
        .cfg_arm_pulse    (cfg_arm_pulse),
        .cfg_open_pulse   (cfg_open_pulse),
        .cfg_close_pulse  (cfg_close_pulse),
        .cfg_reset_pulse  (cfg_reset_pulse),
        .cfg_clear_pulse  (cfg_clear_pulse),
        .st_ddr_ready     (calib_done_100m),
        .st_link_a        (link_a_100m),
        .st_link_b        (link_b_100m),
        .st_link_c        (link_c_100m),
        .st_gate_active   (snap_g_sta[97]),
        .st_remain_ticks  (snap_g_sta[31:0]),
        .st_tick_now      (snap_g_sta[63:32]),
        .st_applied_tick  (snap_g_sta[95:64]),
        .st_applied_valid (snap_g_sta[96]),
        .st_clock_hz      (32'd156_250_000),
        .st_free_slots    (snap_ui_sta[15:0]),
        .st_peak_used     (snap_ui_sta[31:16]),
        .st_gate_open     (snap_g_cnt[31:0]),
        .st_gate_close    (snap_g_cnt[63:32]),
        .st_gate_violation(snap_g_cnt[95:64]),
        .st_gate_reject   (snap_g_cnt[127:96]),
        .st_wr_frames     (snap_ui_cnt[31:0]),
        .st_rd_frames     (snap_ui_cnt[63:32]),
        .st_drops         (snap_ui_cnt[95:64]),
        .st_bresp_err     (snap_ui_cnt[127:96]),
        .st_ddr_bytes     (snap_ui_sta[63:32]),
        .st_out_frames    (snap_out_frames),
        .evt_push         (evt_push),
        .evt_type         (evt_type),
        .evt_param        (evt_param),
        .evt_tick         (evt_tick),
        .dbg_status0      (dbg_status0),
        .dbg_status1      (dbg_status1)
    );

    // =========================================================================
    // F. 正向：SFPA RX → DDR 槽 → G2 → SFPB TX
    // =========================================================================
    assign ddr_in_wr = a_rx_tvalid;

    xpm_fifo_async #(
        .FIFO_MEMORY_TYPE ("block"),
        .FIFO_READ_LATENCY(0),
        .FIFO_WRITE_DEPTH (2048),
        .READ_MODE        ("fwft"),
        .WRITE_DATA_WIDTH (73),
        .READ_DATA_WIDTH  (73),
        .CDC_SYNC_STAGES  (4)
    ) u_fifo_a2ddr (
        .rst        (fifo_rst_in_a2ddr),
        .wr_clk     (clk_a),
        .wr_en      (ddr_in_wr),
        .din        ({a_rx_tlast, a_rx_tkeep, a_rx_tdata}),
        .full       (ddr_in_full),
        .wr_rst_busy(),
        .rd_clk     (ui_clk),
        .rd_en      (ddr_in_rd_en),
        .dout       (ddr_in_dout),
        .empty      (ddr_in_empty),
        .rd_rst_busy()
    );

    relay17_ddr_wr #(.SLOT_BASE(32'h0000_0000)) u_ddr_wr (
        .clk             (ui_clk),
        .rstn            (ui_eng_rstn),
        .s_tdata         (ddr_in_dout[63:0]),
        .s_tkeep         (ddr_in_dout[71:64]),
        .s_tlast         (ddr_in_dout[72]),
        .s_tvalid        (~ddr_in_empty),
        .s_tready        (ddr_in_rd_en),
        .tag_run         (cfg_eng_ui[31:16]),
        .tag_txn         (cfg_eng_ui[15:0]),
        .alloc_req       (wr_alloc_req),
        .alloc_ok        (wr_alloc_ok),
        .alloc_slot      (wr_alloc_slot),
        .reclaim_valid   (wr_reclaim_valid),
        .reclaim_slot    (wr_reclaim_slot),
        .desc_valid      (wr_desc_valid),
        .desc_ready      (wr_desc_ready),
        .desc_data       (wr_desc_data),
        .m_axi_awid      (wr_awid),
        .m_axi_awaddr    (wr_awaddr),
        .m_axi_awlen     (wr_awlen),
        .m_axi_awsize    (wr_awsize),
        .m_axi_awburst   (wr_awburst),
        .m_axi_awlock    (wr_awlock),
        .m_axi_awcache   (wr_awcache),
        .m_axi_awprot    (wr_awprot),
        .m_axi_awqos     (wr_awqos),
        .m_axi_awvalid   (wr_awvalid),
        .m_axi_awready   (wr_awready),
        .m_axi_wdata     (wr_wdata),
        .m_axi_wstrb     (wr_wstrb),
        .m_axi_wlast     (wr_wlast),
        .m_axi_wvalid    (wr_wvalid),
        .m_axi_wready    (wr_wready),
        .m_axi_bid       (wr_bid),
        .m_axi_bresp     (wr_bresp),
        .m_axi_bvalid    (wr_bvalid),
        .m_axi_bready    (wr_bready),
        .cnt_frames      (wr_cnt_frames),
        .cnt_drops       (wr_cnt_drops),
        .cnt_bresp_err   (wr_cnt_bresp),
        .cnt_bytes       (wr_cnt_bytes),
        .cnt_keep_err    (wr_cnt_keep),
        .busy            (wr_busy)
    );

    relay17_slot_pool #(.SLOT_COUNT(128), .SLOT_BYTES(2048)) u_pool (
        .clk             (ui_clk),
        .rstn            (ui_eng_rstn),
        .clr_pulse       (cfg_reset_pulse_sync_ui),
        .alloc_req       (wr_alloc_req),
        .alloc_ok        (wr_alloc_ok),
        .alloc_slot      (wr_alloc_slot),
        .reclaim_valid   (wr_reclaim_valid),
        .reclaim_slot    (wr_reclaim_slot),
        .reclaim_valid_b (rd_reclaim_valid),
        .reclaim_slot_b  (rd_reclaim_slot),
        .reclaim_ready   (),
        .free_slots      (pool_free),
        .peak_used       (pool_peak),
        .total_frames    (pool_frames),
        .total_reclaimed (pool_reclaimed)
    );

    xpm_fifo_sync #(
        .FIFO_MEMORY_TYPE ("block"),
        .FIFO_READ_LATENCY(0),
        .FIFO_WRITE_DEPTH (256),
        .READ_MODE        ("fwft"),
        .WRITE_DATA_WIDTH (96),
        .READ_DATA_WIDTH  (96)
    ) u_desc_fifo (
        .rst        (ui_eng_rstn ? 1'b0 : 1'b1),
        .wr_clk     (ui_clk),
        .wr_en      (wr_desc_valid & ~descfifo_full),
        .din        (wr_desc_data),
        .full       (descfifo_full),
        .wr_rst_busy(),
        .rd_en      (rd_desc_ready),
        .dout       (descfifo_dout),
        .empty      (descfifo_empty),
        .rd_rst_busy()
    );
    assign wr_desc_ready = ~descfifo_full;
    // The gate must know whether a complete frame is pending; that state lives in
    // ui_clk (descriptor FIFO non-empty). Using the output-FIFO empty flag as
    // frame_ready deadlocks against the read-engine permit (sim case T6 caught it).
    xpm_cdc_single #(
        .DEST_SYNC_FF(4), .INIT_SYNC_FF(1), .SIM_ASSERT_CHK(0), .SRC_INPUT_REG(1)
    ) u_cdc_desc_avail (
        .src_clk  (ui_clk),
        .src_in   (~descfifo_empty),
        .dest_clk (clk_b),
        .dest_out (desc_avail_b)
    );


    relay17_ddr_rd #(.SLOT_BASE(32'h0000_0000)) u_ddr_rd (
        .clk            (ui_clk),
        .rstn           (ui_eng_rstn),
        .desc_valid     (~descfifo_empty),
        .desc_ready     (rd_desc_ready),
        .desc_data      (descfifo_dout),
        .start_req      (rd_start_req),
        .start_ack      (rd_start_ack),
        .reclaim_valid  (rd_reclaim_valid),
        .reclaim_slot   (rd_reclaim_slot),
        .m_axi_arid     (rd_arid),
        .m_axi_araddr   (rd_araddr),
        .m_axi_arlen    (rd_arlen),
        .m_axi_arsize   (rd_arsize),
        .m_axi_arburst  (rd_arburst),
        .m_axi_arlock   (rd_arlock),
        .m_axi_arcache  (rd_arcache),
        .m_axi_arprot   (rd_arprot),
        .m_axi_arqos    (rd_arqos),
        .m_axi_arvalid  (rd_arvalid),
        .m_axi_arready  (rd_arready),
        .m_axi_rdata    (rd_rdata),
        .m_axi_rresp    (rd_rresp),
        .m_axi_rlast    (rd_rlast),
        .m_axi_rvalid   (rd_rvalid),
        .m_axi_rready   (rd_rready),
        .o_tdata        (rd_o_tdata),
        .o_tkeep        (rd_o_tkeep),
        .o_tlast        (rd_o_tlast),
        .o_tvalid       (rd_o_tvalid),
        .o_tready       (rd_o_tready),
        .cnt_frames     (rd_cnt_frames),
        .cnt_bytes      (rd_cnt_bytes),
        .cnt_err        (rd_cnt_err),
        .busy           (rd_busy)
    );

    xpm_fifo_async #(
        .FIFO_MEMORY_TYPE ("block"),
        .FIFO_READ_LATENCY(0),
        .FIFO_WRITE_DEPTH (2048),
        .READ_MODE        ("fwft"),
        .WRITE_DATA_WIDTH (73),
        .READ_DATA_WIDTH  (73),
        .CDC_SYNC_STAGES  (4)
    ) u_fifo_out (
        .rst        (fifo_rst_out),
        .wr_clk     (ui_clk),
        .wr_en      (rd_o_tvalid & ~out_full),
        .din        ({rd_o_tlast, rd_o_tkeep, rd_o_tdata}),
        .full       (out_full),
        .wr_rst_busy(),
        .rd_clk     (clk_b),
        .rd_en      (out_rd_en),
        .dout       (out_dout),
        .empty      (out_empty),
        .rd_rst_busy()
    );
    assign rd_o_tready = ~out_full;
    assign out_tdata   = out_dout[63:0];
    assign out_tkeep   = out_dout[71:64];
    assign out_tlast   = out_dout[72];

    // ---- G2 门控（clk_b）----
    always @(posedge clk_b or negedge rst_b_n) begin
        if (!rst_b_n) tx_in_flight <= 1'b0;
        else if (!out_empty && b_tx_tready) tx_in_flight <= ~out_tlast;
    end
    assign tx_idle   = out_empty & ~tx_in_flight;
    assign out_rd_en = (!out_empty) & b_tx_tready;

    assign b_tx_tvalid = !out_empty;
    assign b_tx_tdata  = out_tdata;
    assign b_tx_tkeep  = out_tkeep;
    assign b_tx_tlast  = out_tlast;

    // cfg_open_ms / cfg_budget_ticks / cfg_guard_ticks 是"准静态会话配置"：固件写完
    // 寄存器再发 OPEN 事件，数据在（已同步的）事件之前就稳定。但直接连线会让
    // report_cdc 把它们判成 165 条 CDC-1 Critical（2026-12-12 实测）。改用 XPM 数组
    // 同步器——这是 XPM 对准静态多 bit 配置的官方件，报告里转为 CDC-3(Info)。
    wire [95:0] cfg_gate_b;
    xpm_cdc_array_single #(
        .DEST_SYNC_FF(3), .INIT_SYNC_FF(1), .SIM_ASSERT_CHK(0),
        .SRC_INPUT_REG(1), .WIDTH(96)
    ) u_cdc_cfg_gate (
        .src_clk  (clk_100m),
        .src_in   ({cfg_open_ms, cfg_budget_ticks, cfg_guard_ticks}),
        .dest_clk (clk_b),
        .dest_out (cfg_gate_b)
    );

    // cfg_run_id / cfg_txn_id 同样是准静态会话配置，跨到 ui_clk 打帧标签；
    // 直连会在 report_cdc 里报 CDC-1 Critical，改走 XPM 数组同步器。
    wire [31:0] cfg_eng_ui;
    xpm_cdc_array_single #(
        .DEST_SYNC_FF(3), .INIT_SYNC_FF(1), .SIM_ASSERT_CHK(0),
        .SRC_INPUT_REG(1), .WIDTH(32)
    ) u_cdc_cfg_eng (
        .src_clk  (clk_100m),
        .src_in   ({cfg_run_id, cfg_txn_id}),
        .dest_clk (ui_clk),
        .dest_out (cfg_eng_ui)
    );

    relay17_gate #(.CLK_HZ(156_250_000)) u_gate (
        .clk              (clk_b),
        .rstn             (rst_b_n),
        .cfg_open_pulse   (open_pulse_b),
        .cfg_open_ms      (cfg_gate_b[95:64]),
        .cfg_budget_ticks (cfg_gate_b[63:32]),
        .cfg_guard_ticks  (cfg_gate_b[31:0]),
        .cfg_close_pulse  (close_pulse_b),
        .cfg_reset_pulse  (reset_pulse_b),
        .cfg_clear_pulse  (clear_pulse_b),
        .frame_ready      (desc_avail_b),
        .tx_idle          (tx_idle),
        .frame_in_flight  (tx_in_flight),
        .start_permit     (gate_start_permit),
        .permit_ack       (gate_permit_ack),
        .applied_tick     (gate_applied_tick),
        .applied_valid    (gate_applied_valid),
        .cnt_applied      (),
        .gate_active      (gate_active),
        .remain_ticks     (gate_remain),
        .tick_now         (gate_tick_now),
        .cnt_open         (gate_cnt_open),
        .cnt_close        (gate_cnt_close),
        .cnt_violation    (gate_cnt_viol),
        .cnt_reject_budget(gate_cnt_rej),
        .clock_hz         ()
    );

    xpm_cdc_handshake #(
        .DEST_EXT_HSK   (1),
        .DEST_SYNC_FF   (4),
        .INIT_SYNC_FF   (1),
        .SIM_ASSERT_CHK (0),
        .SRC_SYNC_FF    (4),
        .WIDTH          (1)
    ) u_hs_permit (
        .src_clk   (clk_b),
        .src_in    (1'b1),
        .src_send  (gate_start_permit),
        .src_rcv   (gate_permit_ack),
        .dest_clk  (ui_clk),
        .dest_req  (rd_start_req),
        .dest_ack  (rd_start_ack),
        .dest_out  ()
    );

    // =========================================================================
    // G. 反向：SFPB RX → SFPA TX
    // =========================================================================
    assign ack_rd_en = (!ack_empty) & a_tx_tready;

    xpm_fifo_async #(
        .FIFO_MEMORY_TYPE ("block"),
        .FIFO_READ_LATENCY(0),
        .FIFO_WRITE_DEPTH (1024),
        .READ_MODE        ("fwft"),
        .WRITE_DATA_WIDTH (73),
        .READ_DATA_WIDTH  (73),
        .CDC_SYNC_STAGES  (4)
    ) u_fifo_ack (
        .rst        (fifo_rst_ack),
        .wr_clk     (clk_b),
        .wr_en      (b_rx_tvalid),
        .din        ({b_rx_tlast, b_rx_tkeep, b_rx_tdata}),
        .full       (ack_full),
        .wr_rst_busy(),
        .rd_clk     (clk_a),
        .rd_en      (ack_rd_en),
        .dout       (ack_dout),
        .empty      (ack_empty),
        .rd_rst_busy()
    );
    assign a_tx_tvalid = !ack_empty;
    assign a_tx_tdata  = ack_dout[63:0];
    assign a_tx_tkeep  = ack_dout[71:64];
    assign a_tx_tlast  = ack_dout[72];

    // =========================================================================
    // H. GE1（RGMII）与出口/回程
    // =========================================================================
    gmii_to_rgmii u_gmii_to_rgmii (
        .gmii_rx_clk (clk_mac),
        .gmii_rx_dv  (gmii_rx_dv),
        .gmii_rxd    (gmii_rxd),
        .gmii_tx_clk (gmii_tx_clk),
        .gmii_tx_en  (gmii_tx_en),
        .gmii_txd    (gmii_txd),
        .rgmii_rxc   (eth_rxc),
        .rgmii_rx_ctl(eth_rx_ctl),
        .rgmii_rxd   (eth_rxd),
        .rgmii_txc   (eth_txc),
        .rgmii_tx_ctl(eth_tx_ctl),
        .rgmii_txd   (eth_txd)
    );
    // gmii_tx_clk 只由 gmii_to_rgmii 输出，不再另驱动（避免多驱动）

    relay3_mac u_mac (
        .clk                (clk_mac),
        .rst                (~rst_mac_n),
        .gmii_rxd           (gmii_rxd),
        .gmii_rx_dv         (gmii_rx_dv),
        .gmii_rx_er         (gmii_rx_er),
        .gmii_txd           (gmii_txd),
        .gmii_tx_en         (gmii_tx_en),
        .gmii_tx_er         (gmii_tx_er),
        .rx_tdata           (mac_rx_data),
        .rx_tvalid          (mac_rx_valid),
        .rx_tlast           (mac_rx_last),
        .rx_tuser           (mac_rx_user),
        .tx_tdata           (mac_tx_data),
        .tx_tvalid          (mac_tx_valid),
        .tx_tready          (mac_tx_ready),
        .tx_tlast           (mac_tx_last),
        .tx_tuser           (1'b0),
        .rx_start_packet    (mac_rx_start),
        .rx_error_bad_frame (mac_rx_bad_frame),
        .rx_error_bad_fcs   (mac_rx_bad_fcs),
        .tx_start_packet    (mac_tx_start),
        .tx_error_underflow (mac_tx_underflow)
    );
    assign gmii_rx_er = 1'b0;

    always @(posedge clk_mac or negedge rst_mac_n) begin
        if (!rst_mac_n) rx_in_frame <= 1'b0;
        else if (mac_rx_valid) rx_in_frame <= ~mac_rx_last;
    end

    relay3_rx_buf #(.DEPTH(2048)) u_rxbuf (
        .clk           (clk_mac),
        .rst_n         (rst_mac_n),
        .s_valid       (mac_rx_valid),
        .s_data        (mac_rx_data),
        .s_sop         (rx_sop),
        .s_eop         (rx_eop),
        .s_bad         (mac_rx_user),
        .m_valid       (rxb_valid),
        .m_data        (rxb_data),
        .m_sop         (rxb_sop),
        .m_eop         (rxb_eop),
        .m_bad         (rxb_bad),
        .m_ready       (rxb_ready),
        .o_frames      (rxb_frames),
        .o_drop_frames (rxb_drop),
        .o_bytes       (rxb_bytes)
    );

    assign ext_s_valid = rxb_valid & ~rxb_bad;
    assign rxb_ready   = rxb_bad ? 1'b1 : ext_s_ready;

    ipv4_packet_extract #(
        .MAX_IP_LEN (16'd1500),
        .BOARD_MAC  (BOARD_MAC)
    ) u_extract (
        .clk           (clk_mac),
        .rst_n         (rst_mac_n),
        .s_valid       (ext_s_valid),
        .s_ready       (ext_s_ready),
        .s_data        (rxb_data),
        .s_sop         (rxb_sop),
        .s_eop         (rxb_eop),
        .m_valid       (ext_m_valid),
        .m_ready       (1'b1),
        .m_data        (ext_m_data),
        .m_sop         (ext_m_sop),
        .m_eop         (ext_m_eop),
        .m_ip_src      (),
        .m_ip_dst      (),
        .m_total_len   (),
        .m_ip_id       (),
        .m_csum        (),
        .m_proto       (),
        .m_ttl         (),
        .m_tos         (),
        .m_ihl         (),
        .m_ip_flags    (),
        .m_frag_off    (),
        .m_is_fragment (),
        .o_frame_pulse (ext_o_frame),
        .o_parse_pulse (ext_o_parse),
        .o_drop_pulse  (ext_o_drop),
        .o_drop_reason ()
    );

    axis_word_pack u_pack (
        .clk         (clk_mac),
        .rst         (~rst_mac_n),
        .in_data     (ext_m_data),
        .in_valid    (ext_m_valid),
        .m_tdata     (pack_tdata),
        .m_tkeep     (pack_tkeep),
        .m_tlast     (pack_tlast),
        .m_tvalid    (pack_tvalid),
        .m_tready    (1'b1),
        .o_frame_cnt (pack_frames),
        .o_overflow  (pack_ovf)
    );

    assign rev_rd_en = (!rev_empty) & c_tx_tready;

    xpm_fifo_async #(
        .FIFO_MEMORY_TYPE ("block"),
        .FIFO_READ_LATENCY(0),
        .FIFO_WRITE_DEPTH (1024),
        .READ_MODE        ("fwft"),
        .WRITE_DATA_WIDTH (73),
        .READ_DATA_WIDTH  (73),
        .CDC_SYNC_STAGES  (4)
    ) u_fifo_rev (
        .rst        (fifo_rst_rev),
        .wr_clk     (clk_mac),
        .wr_en      (pack_tvalid & ~rev_full),
        .din        ({pack_tlast, pack_tkeep, pack_tdata}),
        .full       (rev_full),
        .wr_rst_busy(),
        .rd_clk     (clk_c),
        .rd_en      (rev_rd_en),
        .dout       (rev_dout),
        .empty      (rev_empty),
        .rd_rst_busy()
    );
    assign c_tx_tvalid = !rev_empty;
    assign c_tx_tdata  = rev_dout[63:0];
    assign c_tx_tkeep  = rev_dout[71:64];
    assign c_tx_tlast  = rev_dout[72];

    xpm_fifo_async #(
        .FIFO_MEMORY_TYPE ("block"),
        .FIFO_READ_LATENCY(0),
        .FIFO_WRITE_DEPTH (2048),
        .READ_MODE        ("fwft"),
        .WRITE_DATA_WIDTH (73),
        .READ_DATA_WIDTH  (73),
        .CDC_SYNC_STAGES  (4)
    ) u_fifo_outlet (
        .rst        (fifo_rst_outlet),
        .wr_clk     (clk_c),
        .wr_en      (c_rx_tvalid),
        .din        ({c_rx_tlast, c_rx_tkeep, c_rx_tdata}),
        .full       (outlet_full),
        .wr_rst_busy(),
        .rd_clk     (clk_mac),
        .rd_en      (outlet_rd_en),
        .dout       (outlet_dout),
        .empty      (outlet_empty),
        .rd_rst_busy()
    );

    axis_word_unpack_f u_unpack (
        .clk        (clk_mac),
        .rst        (~rst_mac_n),
        .s_tdata    (outlet_dout[63:0]),
        .s_tkeep    (outlet_dout[71:64]),
        .s_tlast    (outlet_dout[72]),
        .s_tvalid   (~outlet_empty),
        .s_tready   (outlet_rd_en),
        .m_data     (up_data),
        .m_valid    (up_valid),
        .m_sop      (up_sop),
        .m_eop      (up_eop),
        .m_ready    (up_ready),
        .o_frames   (),
        .o_bytes    (),
        .o_bad_keep ()
    );

    relay3_rewrap #(
        .SRC_MAC (BOARD_MAC),
        .DST_MAC (HOST_MAC)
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
        .m_sop   (rw_sop),
        .m_eop   (rw_eop),
        .m_ready (rw_ready)
    );

    assign rw_ready     = mac_tx_ready;
    assign mac_tx_data  = rw_data;
    assign mac_tx_valid = rw_valid;
    assign mac_tx_last  = rw_eop;

    // 出口（OUT）帧计数：GE1 TX 侧，供 STATUS OUT 报真实吞吐证据
    reg [31:0] outlet_frames_mac;
    always @(posedge clk_mac or negedge rst_mac_n) begin
        if (!rst_mac_n) outlet_frames_mac <= 32'd0;
        else if (mac_tx_valid && mac_tx_last && mac_tx_ready)
            outlet_frames_mac <= outlet_frames_mac + 32'd1;
    end
    wire [31:0] snap_out_frames;
    relay17_snapshot_xfer #(.W(32), .PERIOD(2048)) u_snap_out_cnt (
        .src_clk  (clk_mac),
        .src_rst  (~rst_mac_n),
        .src_data (outlet_frames_mac),
        .dest_clk (clk_100m),
        .dest_rst (reset_pb),
        .dest_data(snap_out_frames),
        .dest_updates()
    );

    // =========================================================================
    // I. 控制域脉冲跨域（单 bit 脉冲）
    // =========================================================================
    xpm_cdc_pulse #(.DEST_SYNC_FF(4), .INIT_SYNC_FF(0), .REG_OUTPUT(1), .RST_USED(1), .SIM_ASSERT_CHK(0))
    u_p_open  (.src_clk(clk_100m), .src_rst(reset_pb), .src_pulse(cfg_open_pulse),  .dest_clk(clk_b),  .dest_rst(~rst_b_n),     .dest_pulse(open_pulse_b));
    xpm_cdc_pulse #(.DEST_SYNC_FF(4), .INIT_SYNC_FF(0), .REG_OUTPUT(1), .RST_USED(1), .SIM_ASSERT_CHK(0))
    u_p_close (.src_clk(clk_100m), .src_rst(reset_pb), .src_pulse(cfg_close_pulse), .dest_clk(clk_b),  .dest_rst(~rst_b_n),     .dest_pulse(close_pulse_b));
    xpm_cdc_pulse #(.DEST_SYNC_FF(4), .INIT_SYNC_FF(0), .REG_OUTPUT(1), .RST_USED(1), .SIM_ASSERT_CHK(0))
    u_p_reset (.src_clk(clk_100m), .src_rst(reset_pb), .src_pulse(cfg_reset_pulse), .dest_clk(clk_b),  .dest_rst(~rst_b_n),     .dest_pulse(reset_pulse_b));
    xpm_cdc_pulse #(.DEST_SYNC_FF(4), .INIT_SYNC_FF(0), .REG_OUTPUT(1), .RST_USED(1), .SIM_ASSERT_CHK(0))
    u_p_clear (.src_clk(clk_100m), .src_rst(reset_pb), .src_pulse(cfg_clear_pulse), .dest_clk(clk_b),  .dest_rst(~rst_b_n),     .dest_pulse(clear_pulse_b));
    xpm_cdc_pulse #(.DEST_SYNC_FF(4), .INIT_SYNC_FF(1), .REG_OUTPUT(1), .RST_USED(1), .SIM_ASSERT_CHK(0))
    u_p_rstui (.src_clk(clk_100m), .src_rst(reset_pb), .src_pulse(cfg_reset_pulse), .dest_clk(ui_clk), .dest_rst(~ui_eng_rstn), .dest_pulse(cfg_reset_pulse_sync_ui));

    // =========================================================================
    // J. 状态快照 → 控制域
    // =========================================================================
    relay17_snapshot_xfer #(.W(128), .PERIOD(2048)) u_snap_ui_cnt (
        .src_clk  (ui_clk),
        .src_rst  (~ui_eng_rstn),
        .src_data ({wr_cnt_bresp, wr_cnt_drops, rd_cnt_frames, wr_cnt_frames}),
        .dest_clk (clk_100m),
        .dest_rst (reset_pb),
        .dest_data(snap_ui_cnt),
        .dest_updates()
    );

    relay17_snapshot_xfer #(.W(128), .PERIOD(2048)) u_snap_ui_sta (
        .src_clk  (ui_clk),
        .src_rst  (~ui_eng_rstn),
        .src_data ({63'd0, calib_done, wr_cnt_bytes, pool_peak, pool_free}),
        .dest_clk (clk_100m),
        .dest_rst (reset_pb),
        .dest_data(snap_ui_sta),
        .dest_updates()
    );

    relay17_snapshot_xfer #(.W(128), .PERIOD(2048)) u_snap_g_cnt (
        .src_clk  (clk_b),
        .src_rst  (~rst_b_n),
        .src_data ({gate_cnt_rej, gate_cnt_viol, gate_cnt_close, gate_cnt_open}),
        .dest_clk (clk_100m),
        .dest_rst (reset_pb),
        .dest_data(snap_g_cnt),
        .dest_updates()
    );

    relay17_snapshot_xfer #(.W(128), .PERIOD(2048)) u_snap_g_sta (
        .src_clk  (clk_b),
        .src_rst  (~rst_b_n),
        .src_data ({30'd0, gate_active, gate_applied_valid, gate_applied_tick,
                    gate_tick_now, gate_remain}),
        .dest_clk (clk_100m),
        .dest_rst (reset_pb),
        .dest_data(snap_g_sta),
        .dest_updates()
    );

    // =========================================================================
    // K. 事件产生（控制域对 PL 计数快照做边沿检测）
    // =========================================================================
    always @(posedge clk_100m or negedge sys_rst_n) begin
        if (!sys_rst_n) begin
            ev_open_d  <= 32'd0;
            ev_close_d <= 32'd0;
            ev_viol_d  <= 32'd0;
            ev_rej_d   <= 32'd0;
            ev_drop_d  <= 32'd0;
            ev_tick_r  <= 32'd0;
        end else begin
            ev_tick_r  <= ev_tick_r + 32'd1;
            ev_open_d  <= snap_g_cnt[31:0];
            ev_close_d <= snap_g_cnt[63:32];
            ev_viol_d  <= snap_g_cnt[95:64];
            ev_rej_d   <= snap_g_cnt[127:96];
            ev_drop_d  <= snap_ui_cnt[95:64];
        end
    end

    assign ev_open_hit  = (snap_g_cnt[31:0]   != ev_open_d);
    assign ev_close_hit = (snap_g_cnt[63:32]  != ev_close_d);
    assign ev_viol_hit  = (snap_g_cnt[95:64]  != ev_viol_d);
    assign ev_rej_hit   = (snap_g_cnt[127:96] != ev_rej_d);
    assign ev_drop_hit  = (snap_ui_cnt[95:64] != ev_drop_d);

    assign evt_push  = ev_open_hit | ev_viol_hit | ev_rej_hit | ev_drop_hit | ev_close_hit;
    assign evt_type  = ev_open_hit  ? 8'h01 :
                       ev_viol_hit  ? 8'h02 :
                       ev_rej_hit   ? 8'h03 :
                       ev_drop_hit  ? 8'h04 : 8'h05;
    assign evt_param = {8'd0, snap_g_sta[15:0]};
    assign evt_tick  = ev_tick_r;

    // =========================================================================
    // L. 固定输出与 LED
    // =========================================================================
    assign eth_rst_n       = sys_rst_n;
    assign sfpa_tx_disable = 1'b0;
    assign sfpa_rs0        = 1'b1;
    assign sfpa_rs1        = 1'b1;
    assign sfpb_tx_disable = 1'b0;
    assign sfpb_rs0        = 1'b1;
    assign sfpb_rs1        = 1'b1;
    assign sfpc_tx_disable = 1'b0;
    assign sfpc_rs0        = 1'b1;
    assign sfpc_rs1        = 1'b1;

    assign led_link = a_ch_up & b_ch_up & c_ch_up;

    always @(posedge clk_b or negedge rst_b_n) begin
        if (!rst_b_n) led_tog <= 1'b0;
        else          led_tog <= ~led_tog;
    end
    assign led_loop = led_tog;

    // =========================================================================
    // M. 调试核（R5 "同次 LTX"；也让 R6 上板可观测）
    // =========================================================================
    // ---- slow status bits across domains (XPM_CDC_SINGLE carries scoped constraints) ----
    xpm_cdc_single #(.DEST_SYNC_FF(4), .INIT_SYNC_FF(1), .SIM_ASSERT_CHK(0), .SRC_INPUT_REG(1))
    u_cdc_calib (.src_clk(ui_clk),  .src_in(calib_done), .dest_clk(clk_100m), .dest_out(calib_done_100m));
    xpm_cdc_single #(.DEST_SYNC_FF(4), .INIT_SYNC_FF(1), .SIM_ASSERT_CHK(0), .SRC_INPUT_REG(1))
    u_cdc_la    (.src_clk(clk_a),   .src_in(a_ch_up),    .dest_clk(clk_100m), .dest_out(link_a_100m));
    xpm_cdc_single #(.DEST_SYNC_FF(4), .INIT_SYNC_FF(1), .SIM_ASSERT_CHK(0), .SRC_INPUT_REG(1))
    u_cdc_lb    (.src_clk(clk_b),   .src_in(b_ch_up),    .dest_clk(clk_100m), .dest_out(link_b_100m));
    xpm_cdc_single #(.DEST_SYNC_FF(4), .INIT_SYNC_FF(1), .SIM_ASSERT_CHK(0), .SRC_INPUT_REG(1))
    u_cdc_lc    (.src_clk(clk_c),   .src_in(c_ch_up),    .dest_clk(clk_100m), .dest_out(link_c_100m));

    vio_ddr u_vio_ddr (
        .clk       (ui_clk),
        .probe_in0 ({31'd0, calib_done}),
        .probe_in1 (wr_cnt_frames),
        .probe_in2 (rd_cnt_frames),
        .probe_in3 (wr_cnt_drops),
        .probe_in4 (wr_cnt_bresp),
        .probe_in5 ({16'd0, pool_free}),
        .probe_in6 ({16'd0, pool_peak}),
        .probe_in7 (wr_cnt_bytes)
    );

    vio_g2 u_vio_g2 (
        .clk       (clk_b),
        .probe_in0 ({31'd0, gate_active}),
        .probe_in1 (gate_remain),
        .probe_in2 (gate_applied_tick),
        .probe_in3 (gate_cnt_open),
        .probe_in4 (gate_cnt_close),
        .probe_in5 (gate_cnt_viol),
        .probe_in6 (gate_cnt_rej),
        .probe_in7 (gate_tick_now)
    );

endmodule
