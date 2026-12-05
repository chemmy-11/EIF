// =============================================================================
// prj14_top.v — prj14 M1 顶层（纯硬件整帧转发）
// -----------------------------------------------------------------------------
// 入口：eth_rxc → rgmii_if → prj14_mac → prj14_p2_classify
//             → prj14_slot_in（字节写/字读）→ record_tx → Aurora TX
// 出口：Aurora RX → record_rx（字写）→ prj14_slot_out（字节读）→ prj14_mac TX → rgmii_if
// 控制：prj14_session（HELLO 握手 / 信用 / ACK / BYE / 序号）
//
// 三个时钟域：clk_mac（rgmii_if 的 125 MHz）、clk_aur（Aurora user_clk_out）、
//             clk_init（板载 100 MHz，另经 MMCM 出 300 MHz 给 IDELAYCTRL）
//
// 本版（2026-12-04 收口）相对上一版的结构变化
//   1. 数据面整体抽到 `rtl/prj14_endpoint.v`，顶层与 `sim/tb_prj14_dual.v`
//      实例化**同一个模块**，双端仿真因此走的就是顶层的仲裁与会话路径。
//   2. 远端信用真正门控 DATA，且信用是**累计**计数（理由见 prj14_endpoint.v 文件头）。
//   3. 会话输入 `frames_done` 的跨域在 endpoint 内做（toggle 同步 + 目标域重计数）。
//   4. 新增 `vio_0`：JTAG 上的角色配置与计数器观测（本轮之前工程里一个 VIO 都没有）。
//
// 接线决定（都有证据，别随手改）：
//   1. Aurora 支撑逻辑用 `aurora_64b66b_0_support`（单 lane 自包含），不是 prj13 的
//      `_support_ext`（带 QPLL 级联脚，给双通道共享 QPLL）。
//      见 docs/FIX_prj14_aurora_support_level_2026-12-04.md
//   2. Aurora 数据端口是 [0:63]（升序），这里按位置直接连 [63:0]，等价于位序翻转。
//      prj13 签收版就是这么接的；两端相同则翻转对称、对 CRC 透明。
//      **光纤上的真实字节序尚未用仪器确认**，上板后要用金向量核对。
//   3. record_tx 的 req_slot 是未使用端口（全文件仅端口表 1 处），在 endpoint 里接 0。
//   4. record_tx 的 send_req 是单拍脉冲、只在 !busy 受理（rtl/record_tx.v:31-32），
//      所以仲裁器锁存请求并等 done_pulse。
//   5. VIO 挂在 clk_aur：所有被观测的计数器都在这个域，因此**不引入任何新的跨域**。
//      Aurora 的 user_clk 由 GT 参考时钟经 MMCM 产生，只要 gt_pll_lock 就有时钟，
//      不依赖光模块/光纤，所以握手前也能用 JTAG 改角色。
//      dbg_hub 仍挂 clk_init（见 scripts/build_r0.tcl）。
//
// M1 明确不做：光链路恢复后的重传/重排、ILA 之外的运行时调试、外部 DDR4 旁路。
// =============================================================================
`default_nettype none

`include "prj14_pkg.vh"

module prj14_top #(
    parameter [15:0]  LOCAL_PORT = 16'd47001,
    parameter [15:0]  CONFIG_ID  = 16'hA55A,
    parameter [15:0]  EPOCH      = 16'h0001
) (
    input  wire        init_clk_p, init_clk_n,
    input  wire        sys_rst_n,
    input  wire        key,
    input  wire        eth_rxc,
    input  wire [3:0]  eth_rxd,
    input  wire        eth_rx_ctl,
    output wire        eth_txc,
    output wire [3:0]  eth_txd,
    output wire        eth_tx_ctl,
    output wire        eth_rst_n,
    output wire        sfp_tx_disable,
    output wire        sfp_rs0,
    output wire        sfp_rs1,
    input  wire        gt_refclk_p, gt_refclk_n,
    input  wire        sfp_rx_p, sfp_rx_n,
    output wire        sfp_tx_p, sfp_tx_n,
    output wire        led_link,
    output wire        led_loop
);

    // =========================================================================
    // 时钟
    // =========================================================================
    wire clk_init_ibuf, clk_init;
    wire clk_mac;
    wire clk_aur;
    wire clk_ref300;
    wire mmcm300_locked;
    wire mmcm300_fb_raw, mmcm300_fb;

    // 注意：这里**不能**写 DIFF_TERM("TRUE")。实测 place 前的 DRC 会报
    //   ERROR: [DRC PORTPROP-6] Port init_clk_p has property DIFF_TERM_ADV set,
    //   but its I/O Standard, DIFF_HSTL_I_12, does not support this property.
    //   ERROR: [Vivado_Tcl 4-23] Error(s) found during DRC. Placer not run.
    // 板上这对时钟是外部端接，不用片上端接。
    // 引脚与 IOSTANDARD 一律由 xdc/prj14_board.xdc:86-87 提供
    // （AK17/AK16 + DIFF_HSTL_I_12），RTL 不要再重复写，避免两处打架。
    // **DIFF_HSTL_I_12 这个标准本身仍未按实际 bank 电压核对（未标定项）。**
    IBUFDS u_ibuf_init (
        .I(init_clk_p), .IB(init_clk_n), .O(clk_init_ibuf)
    );
    BUFG u_bufg_init (.I(clk_init_ibuf), .O(clk_init));

    // 100 MHz x12 = 1200 MHz VCO, /4 = 300 MHz（UltraScale+ IDELAYE3 下限）
    MMCME3_ADV #(
        .BANDWIDTH("OPTIMIZED"), .CLKFBOUT_MULT_F(12.0), .CLKIN1_PERIOD(10.0),
        .CLKOUT0_DIVIDE_F(4.0), .DIVCLK_DIVIDE(1), .REF_JITTER1(0.010),
        .STARTUP_WAIT("FALSE")
    ) u_mmcm300 (
        .CLKIN1(clk_init), .CLKFBIN(mmcm300_fb), .CLKFBOUT(mmcm300_fb_raw),
        .CLKOUT0(clk_ref300), .LOCKED(mmcm300_locked),
        .PWRDWN(1'b0), .RST(~sys_rst_n)
    );
    BUFG u_bufg300fb (.I(mmcm300_fb_raw), .O(mmcm300_fb));

    // =========================================================================
    // 复位（各域异步拉低、同步释放）
    // =========================================================================
    (* ASYNC_REG = "TRUE" *) reg [1:0] rst_init_sync = 2'b00;
    always @(posedge clk_init or negedge sys_rst_n)
        if (!sys_rst_n) rst_init_sync <= 2'b00;
        else            rst_init_sync <= {rst_init_sync[0], 1'b1};

    (* ASYNC_REG = "TRUE" *) reg [1:0] rst_mac_sync = 2'b00;
    always @(posedge clk_mac or negedge sys_rst_n)
        if (!sys_rst_n) rst_mac_sync <= 2'b00;
        else            rst_mac_sync <= {rst_mac_sync[0], 1'b1};

    wire aur_sys_reset;
    wire aur_rst_n = sys_rst_n & ~aur_sys_reset;
    (* ASYNC_REG = "TRUE" *) reg [1:0] rst_aur_sync = 2'b00;
    always @(posedge clk_aur or negedge aur_rst_n)
        if (!aur_rst_n) rst_aur_sync <= 2'b00;
        else            rst_aur_sync <= {rst_aur_sync[0], 1'b1};

    // The vendor reset_pb debounce runs on USER_CLK. Release this input
    // independently of sys_reset_out, which this path helps generate.
    (* ASYNC_REG = "TRUE" *) reg [1:0] aur_button_n = 2'b00;
    always @(posedge clk_aur or negedge sys_rst_n)
        if (!sys_rst_n) aur_button_n <= 2'b00;
        else            aur_button_n <= {aur_button_n[0], 1'b1};

    wire rst_init = ~rst_init_sync[1];
    wire rst_mac  = ~rst_mac_sync[1];
    wire rst_aur  = ~rst_aur_sync[1];

    assign eth_rst_n      = sys_rst_n;
    assign sfp_tx_disable = 1'b0;
    assign sfp_rs0        = 1'b1;
    assign sfp_rs1        = 1'b1;

    // =========================================================================
    // RGMII
    // =========================================================================
    wire [7:0] gmii_rxd, gmii_txd;
    wire gmii_rx_dv, gmii_rx_er, gmii_tx_en, gmii_tx_er;
    (* ASYNC_REG = "TRUE" *) reg [1:0] ref_lock_sync = 0;
    always @(posedge clk_init)
        ref_lock_sync <= {ref_lock_sync[0], mmcm300_locked};

    wire [2:0] rxcal_command;
    wire [44:0] rxcal_taps;
    (* KEEP = "TRUE" *) wire [31:0] rxcal_status;
    (* KEEP = "TRUE" *) wire [44:0] rxcal_before, rxcal_after, rxcal_default;
    (* MARK_DEBUG = "TRUE" *) wire [4:0] rxcal_rise, rxcal_fall;
    wire [1:0] rx_mac_errors;
    (* MARK_DEBUG = "TRUE" *) reg [11:0] rxcal_gmii = 0;
    always @(posedge clk_mac)
        rxcal_gmii <= {rx_mac_errors, gmii_rx_er, gmii_rx_dv, gmii_rxd};

    rgmii_if u_rgmii (
        .clk_ref300(clk_ref300), .ref_locked(ref_lock_sync[1]),
        .rst(rst_init), .rst_mac(rst_mac),
        .rgmii_rxc(eth_rxc), .rgmii_rxd(eth_rxd), .rgmii_rx_ctl(eth_rx_ctl),
        .rgmii_txc(eth_txc), .rgmii_txd(eth_txd), .rgmii_tx_ctl(eth_tx_ctl),
        .gmii_clk(clk_mac), .gmii_rxd(gmii_rxd), .gmii_rx_dv(gmii_rx_dv),
        .gmii_rx_er(gmii_rx_er), .gmii_txd(gmii_txd), .gmii_tx_en(gmii_tx_en),
        .gmii_tx_er(gmii_tx_er), .rx_rise(rxcal_rise), .rx_fall(rxcal_fall),
        .cfg_clk(clk_init), .cfg_command(rxcal_command), .cfg_taps(rxcal_taps),
        .cfg_status(rxcal_status), .tap_before(rxcal_before),
        .tap_after(rxcal_after), .tap_default(rxcal_default)
    );

    vio_rxcal u_vio_rxcal (
        .clk(clk_init), .probe_in0(rxcal_status), .probe_in1(rxcal_before),
        .probe_in2(rxcal_after), .probe_in3(rxcal_default),
        .probe_out0(rxcal_taps), .probe_out1(rxcal_command)
    );

    // =========================================================================
    // Aurora 64B/66B（支撑逻辑自带时钟/复位/GT common）
    // =========================================================================
    wire [63:0] aur_rx_tdata;
    wire [7:0]  aur_rx_tkeep;
    wire        aur_rx_tlast, aur_rx_tvalid;
    wire [63:0] aur_tx_tdata;
    wire [7:0]  aur_tx_tkeep;
    wire        aur_tx_tlast, aur_tx_tvalid, aur_tx_tready;
    wire        channel_up, lane_up, hard_err, soft_err;
    wire        gt_pll_lock, link_reset_out, bufg_gt_clr_out;
    wire        mmcm_not_locked_out, tx_out_clk;
    wire        sync_clk;
    wire [31:0] drp_rdata;
    wire [1:0]  drp_bresp, drp_rresp;
    wire        drp_awready, drp_wready, drp_bvalid, drp_arready, drp_rvalid;

    wire [0:63] ip_tx_data, ip_rx_data;
    wire [0:7] ip_tx_keep, ip_rx_keep;
    prj14_aurora_lanes u_lanes (
        .tx_data(aur_tx_tdata), .tx_keep(aur_tx_tkeep),
        .ip_tx_data(ip_tx_data), .ip_tx_keep(ip_tx_keep),
        .ip_rx_data(ip_rx_data), .ip_rx_keep(ip_rx_keep),
        .rx_data(aur_rx_tdata), .rx_keep(aur_rx_tkeep)
    );

    aurora_64b66b_0_support u_aurora (
        .s_axi_tx_tdata  (ip_tx_data),
        .s_axi_tx_tlast  (aur_tx_tlast),
        .s_axi_tx_tkeep  (ip_tx_keep),
        .s_axi_tx_tvalid (aur_tx_tvalid),
        .s_axi_tx_tready (aur_tx_tready),
        .m_axi_rx_tdata  (ip_rx_data),
        .m_axi_rx_tlast  (aur_rx_tlast),
        .m_axi_rx_tkeep  (ip_rx_keep),
        .m_axi_rx_tvalid (aur_rx_tvalid),
        .rxp (sfp_rx_p),
        .rxn (sfp_rx_n),
        .txp (sfp_tx_p),
        .txn (sfp_tx_n),
        .gt_refclk1_p (gt_refclk_p),
        .gt_refclk1_n (gt_refclk_n),
        .hard_err   (hard_err),
        .soft_err   (soft_err),
        .channel_up (channel_up),
        .lane_up    (lane_up),
        .user_clk_out (clk_aur),
        .sync_clk_out (sync_clk),
        .reset_pb     (~aur_button_n[1]),
        .gt_rxcdrovrden_in (1'b0),
        .power_down   (1'b0),
        .loopback     (3'b000),
        .pma_init     (rst_init),
        .gt_pll_lock  (gt_pll_lock),
        .s_axi_awaddr (32'd0), .s_axi_awvalid(1'b0), .s_axi_awready(drp_awready),
        .s_axi_wdata  (32'd0), .s_axi_wstrb  (4'd0), .s_axi_wvalid (1'b0),
        .s_axi_wready (drp_wready),
        .s_axi_bvalid (drp_bvalid), .s_axi_bresp(drp_bresp), .s_axi_bready(1'b1),
        .s_axi_araddr (32'd0), .s_axi_arvalid(1'b0), .s_axi_arready(drp_arready),
        .s_axi_rdata  (drp_rdata), .s_axi_rvalid(drp_rvalid), .s_axi_rresp(drp_rresp),
        .s_axi_rready (1'b1),
        .init_clk     (clk_init),
        .link_reset_out    (link_reset_out),
        .mmcm_not_locked_out (mmcm_not_locked_out),
        .bufg_gt_clr_out   (bufg_gt_clr_out),
        .sys_reset_out     (aur_sys_reset),
        .tx_out_clk        (tx_out_clk)
    );

    // =========================================================================
    // 数据面（与双端仿真共用的同一个模块）
    // =========================================================================
    wire [31:0] dbg_session;
    wire        dbg_hs_done, dbg_credit_zero, dbg_tx_busy;
    wire [31:0] dbg_credit, dbg_credit_left, dbg_data_sent, dbg_grant;
    wire [15:0] dbg_in_pub, dbg_in_sent, dbg_out_pub, dbg_out_sent;
    wire [15:0] dbg_drop_in_noslot, dbg_drop_in_bad, dbg_drop_in_len, dbg_drop_out_noslot;
    wire [15:0] dbg_rx_err, dbg_sess_err, dbg_rebuild;
    wire [5:0]  dbg_out_free;

    wire [1:0] role_sel;
    wire [2:0] dbg_role;
    wire [479:0] stats_mac;
    wire [511:0] stats_aur;

    prj14_endpoint #(
        .LOCAL_PORT(LOCAL_PORT),
        .CONFIG_ID(CONFIG_ID),
        .EPOCH    (EPOCH)
    ) u_ep (
        .clk_mac(clk_mac), .rst_mac(rst_mac),
        .clk_aur(clk_aur), .rst_aur(rst_aur),
        .role_sel(role_sel),
        .link_up(channel_up),
        .gmii_rxd(gmii_rxd), .gmii_rx_dv(gmii_rx_dv), .gmii_rx_er(gmii_rx_er),
        .gmii_txd(gmii_txd), .gmii_tx_en(gmii_tx_en), .gmii_tx_er(gmii_tx_er),
        .au_tx_tdata(aur_tx_tdata), .au_tx_tlast(aur_tx_tlast),
        .au_tx_tkeep(aur_tx_tkeep), .au_tx_tvalid(aur_tx_tvalid),
        .au_tx_tready(aur_tx_tready),
        .au_rx_tdata(aur_rx_tdata), .au_rx_tlast(aur_rx_tlast),
        .au_rx_tkeep(aur_rx_tkeep), .au_rx_tvalid(aur_rx_tvalid),
        .dbg_role(dbg_role), .dbg_session(dbg_session), .dbg_hs_done(dbg_hs_done),
        .dbg_credit(dbg_credit), .dbg_credit_left(dbg_credit_left),
        .dbg_data_sent(dbg_data_sent), .dbg_grant(dbg_grant),
        .dbg_credit_zero(dbg_credit_zero),
        .dbg_in_pub(dbg_in_pub), .dbg_in_sent(dbg_in_sent),
        .dbg_out_pub(dbg_out_pub), .dbg_out_sent(dbg_out_sent),
        .dbg_drop_in_noslot(dbg_drop_in_noslot), .dbg_drop_in_bad(dbg_drop_in_bad),
        .dbg_drop_in_len(dbg_drop_in_len), .dbg_drop_out_noslot(dbg_drop_out_noslot),
        .dbg_rx_err(dbg_rx_err), .dbg_sess_err(dbg_sess_err),
        .dbg_rebuild(dbg_rebuild), .dbg_out_free(dbg_out_free),
        .dbg_tx_busy(dbg_tx_busy), .stats_mac(stats_mac), .stats_aur(stats_aur),
        .dbg_rx_mac_errors(rx_mac_errors)
    );

    // =========================================================================
    // JTAG snapshot banks. Each VIO reads only its local clock domain.
    // =========================================================================
    wire snap_cmd, snap_ready;
    wire [31:0] snap_mac_gen, snap_aur_gen;
    wire [479:0] snap_mac;
    wire [511:0] snap_aur;
    prj14_snapshot u_snapshot (
        .clk_mac(clk_mac), .clk_aur(clk_aur), .command(snap_cmd),
        .stats_mac(stats_mac), .stats_aur(stats_aur),
        .mac_sample(snap_mac), .aur_sample(snap_aur),
        .mac_generation(snap_mac_gen), .aur_generation(snap_aur_gen), .ready(snap_ready)
    );

    // Keep a single VIO bus. A combinational concatenation becomes one
    // hw_probe per named net in the generated LTX, including constants.
    (* DONT_TOUCH = "TRUE" *) reg [31:0] live_status = {~CONFIG_ID, 16'hFFFF};
    always @(posedge clk_aur) begin
        if (!aur_button_n[1])
            live_status <= {~CONFIG_ID, 16'hFFFF};
        else
            live_status <= {CONFIG_ID, 2'd0, snap_cmd, role_sel, dbg_role, snap_ready,
                            dbg_hs_done, channel_up, lane_up, hard_err, soft_err,
                            1'b0, dbg_credit_zero};
    end

    (* KEEP = "TRUE" *) wire [127:0] snap_aur0 = snap_aur[0+:128];
    (* KEEP = "TRUE" *) wire [127:0] snap_aur1 = snap_aur[128+:128];
    (* KEEP = "TRUE" *) wire [127:0] snap_aur2 = snap_aur[256+:128];
    (* KEEP = "TRUE" *) wire [127:0] snap_aur3 = snap_aur[384+:128];
    (* KEEP = "TRUE" *) wire [159:0] snap_mac0 = snap_mac[0+:160];
    (* KEEP = "TRUE" *) wire [159:0] snap_mac1 = snap_mac[160+:160];
    (* KEEP = "TRUE" *) wire [159:0] snap_mac2 = snap_mac[320+:160];

    vio_0 u_vio (
        .clk(clk_aur),
        .probe_in0(live_status), .probe_in1(snap_aur_gen),
        .probe_in2(snap_aur0), .probe_in3(snap_aur1),
        .probe_in4(snap_aur2), .probe_in5(snap_aur3),
        .probe_out0(role_sel), .probe_out1(snap_cmd)
    );
    vio_mac u_vio_mac (
        .clk(clk_mac), .probe_in0(snap_mac_gen),
        .probe_in1(snap_mac0), .probe_in2(snap_mac1),
        .probe_in3(snap_mac2)
    );

    // =========================================================================
    // 观测
    // =========================================================================
    assign led_link = channel_up;
    assign led_loop = dbg_hs_done;

endmodule

`default_nettype wire
