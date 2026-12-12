`timescale 1ns/1ps
module relay17_top (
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

    // =========================================================================

    wire clk_init_raw, clk_init, clk_mac, clk_a, clk_b, clk_c, ui_clk, ui_reset, calibrated;
    IBUFDS u_ibuf_init (.I(init_clk_p), .IB(init_clk_n), .O(clk_init_raw));
    BUFG u_bufg_init (.I(clk_init_raw), .O(clk_init));
    wire reset_pb;
    xpm_cdc_async_rst #(.DEST_SYNC_FF(4)) reset_init (
        .src_arst(!sys_rst_n), .dest_clk(clk_init), .dest_arst(reset_pb));
    reg [7:0] pma_wait = 0;
    always @(posedge clk_init) begin
        if (reset_pb) pma_wait <= 0;
        else if (!(&pma_wait)) pma_wait <= pma_wait + 1'b1;
    end
    wire pma_init = !(&pma_wait);

    wire [7:0] gmii_rx, gmii_tx;
    wire gmii_dv, gmii_rx_err, gmii_en, gmii_tx_err;
    rgmii_rx_prj16 u_rgmii_rx (
        .gmii_rx_clk(clk_mac), .rgmii_rxc(eth_rxc), .rgmii_rx_ctl(eth_rx_ctl),
        .rgmii_rxd(eth_rxd), .gmii_rx_dv(gmii_dv), .gmii_rx_er(gmii_rx_err), .gmii_rxd(gmii_rx));
    rgmii_tx_prj16 u_rgmii_tx (
        .gmii_tx_clk(clk_mac), .gmii_tx_en(gmii_en), .gmii_tx_er(gmii_tx_err),
        .gmii_txd(gmii_tx), .rgmii_txc(eth_txc), .rgmii_tx_ctl(eth_tx_ctl), .rgmii_txd(eth_txd));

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


    wire        refclk1_shared;
    wire        sh_qpllclk, sh_qpllrefclk, sh_qplllock, sh_qpllrefclklost;
    wire        b_qpllreset, c_qpllreset, ext_qpllreset;


    wire rst_a,rst_b,rst_c;
    xpm_cdc_async_rst #(.DEST_SYNC_FF(4)) ra(.src_arst(!sys_rst_n),.dest_clk(clk_a),.dest_arst(rst_a));
    xpm_cdc_async_rst #(.DEST_SYNC_FF(4)) rb(.src_arst(!sys_rst_n),.dest_clk(clk_b),.dest_arst(rst_b));
    xpm_cdc_async_rst #(.DEST_SYNC_FF(4)) rc(.src_arst(!sys_rst_n),.dest_clk(clk_c),.dest_arst(rst_c));
    assign ext_qpllreset=b_qpllreset | c_qpllreset;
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
        .reset_pb               (rst_a),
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
        .init_clk               (clk_init),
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
        .reset_pb               (rst_b),
        .loopback               (3'b000),
        .pma_init               (pma_init),
        .init_clk               (clk_init),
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
        .reset_pb               (rst_c),
        .loopback               (3'b000),
        .pma_init               (pma_init),
        .init_clk               (clk_init),
        .gt_pll_lock            (),
        .refclk1_shared         (refclk1_shared),
        .gt_qpllclk_shared      (sh_qpllclk),
        .gt_qpllrefclk_shared   (sh_qpllrefclk),
        .gt_qplllock_shared     (sh_qplllock),
        .gt_qpllrefclklost_shared (sh_qpllrefclklost),
        .gt_to_common_qpllreset_out (c_qpllreset)
    );

    // =========================================================================
    // Board controls
    // =========================================================================
    assign eth_rst_n       = !reset_pb;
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
    assign led_loop=calibrated;
    wire host_start, host_busy, host_done, host_ready;
    wire [127:0] host_command;
    wire [511:0] host_response;
    relay_control_wrapper control (
        .clk(clk_init), .reset(reset_pb || !host_ready),
        .uart_rx(uart_rxd), .uart_tx(uart_txd),
        .ready(host_ready), .busy(host_busy), .done(host_done),
        .response(host_response), .start(host_start), .command(host_command)
    );
    wire [31:0] awaddr;
    wire [7:0] awlen;
    wire awvalid;
    wire [511:0] wdata;
    wire wlast;
    wire wvalid;
    wire bready;
    wire [31:0] araddr;
    wire [7:0] arlen;
    wire arvalid;
    wire rready;
    wire awready;
    wire wready;
    wire [1:0] bresp;
    wire bvalid;
    wire arready;
    wire [511:0] rdata;
    wire [1:0] rresp;
    wire rlast;
    wire rvalid;
    ddr4_0 u_ddr4 (
        .c0_sys_clk_i(clk_init), .sys_rst(reset_pb), .c0_init_calib_complete(calibrated),
        .c0_ddr4_ui_clk(ui_clk), .c0_ddr4_ui_clk_sync_rst(ui_reset), .c0_ddr4_aresetn(!ui_reset),
        .c0_ddr4_adr(c0_ddr4_adr),
        .c0_ddr4_ba(c0_ddr4_ba),
        .c0_ddr4_cke(c0_ddr4_cke),
        .c0_ddr4_cs_n(c0_ddr4_cs_n),
        .c0_ddr4_dm_dbi_n(c0_ddr4_dm_dbi_n),
        .c0_ddr4_dq(c0_ddr4_dq),
        .c0_ddr4_dqs_c(c0_ddr4_dqs_c),
        .c0_ddr4_dqs_t(c0_ddr4_dqs_t),
        .c0_ddr4_odt(c0_ddr4_odt),
        .c0_ddr4_bg(c0_ddr4_bg),
        .c0_ddr4_reset_n(c0_ddr4_reset_n),
        .c0_ddr4_act_n(c0_ddr4_act_n),
        .c0_ddr4_ck_c(c0_ddr4_ck_c),
        .c0_ddr4_ck_t(c0_ddr4_ck_t),
        .c0_ddr4_s_axi_awaddr(awaddr),
        .c0_ddr4_s_axi_awlen(awlen),
        .c0_ddr4_s_axi_awvalid(awvalid),
        .c0_ddr4_s_axi_wdata(wdata),
        .c0_ddr4_s_axi_wlast(wlast),
        .c0_ddr4_s_axi_wvalid(wvalid),
        .c0_ddr4_s_axi_bready(bready),
        .c0_ddr4_s_axi_araddr(araddr),
        .c0_ddr4_s_axi_arlen(arlen),
        .c0_ddr4_s_axi_arvalid(arvalid),
        .c0_ddr4_s_axi_rready(rready),
        .c0_ddr4_s_axi_awready(awready),
        .c0_ddr4_s_axi_wready(wready),
        .c0_ddr4_s_axi_bresp(bresp),
        .c0_ddr4_s_axi_bvalid(bvalid),
        .c0_ddr4_s_axi_arready(arready),
        .c0_ddr4_s_axi_rdata(rdata),
        .c0_ddr4_s_axi_rresp(rresp),
        .c0_ddr4_s_axi_rlast(rlast),
        .c0_ddr4_s_axi_rvalid(rvalid),
        .c0_ddr4_s_axi_awid(4'd0), .c0_ddr4_s_axi_arid(4'd0),
        .c0_ddr4_s_axi_awsize(3'd6), .c0_ddr4_s_axi_arsize(3'd6),
        .c0_ddr4_s_axi_awburst(2'b01), .c0_ddr4_s_axi_arburst(2'b01),
        .c0_ddr4_s_axi_awprot(3'd0), .c0_ddr4_s_axi_arprot(3'd0),
        .c0_ddr4_s_axi_awcache(4'd0), .c0_ddr4_s_axi_arcache(4'd0),
        .c0_ddr4_s_axi_awlock(1'b0), .c0_ddr4_s_axi_arlock(1'b0),
        .c0_ddr4_s_axi_awqos(4'd0), .c0_ddr4_s_axi_arqos(4'd0),
        .c0_ddr4_s_axi_wstrb(64'hffffffffffffffff)
    );

    wire [63:0] tick;
    wire [7:0] occupancy, faults;
    wire [31:0] remaining, committed, retired, starts, ack_frames;
    wire [31:0] ack_c_frames,accepted_c,sent_mac,rejected_c,rejected_a;
    wire [7:0] out_used, out_peak, ingress_used;
    relay_logic logic_path (
        .reset(!sys_rst_n), .mac_clk(clk_mac), .ui_clk(ui_clk), .tx_clk(clk_b), .ctl_clk(clk_init),
        .ui_reset(ui_reset), .calibrated(calibrated), .link_a(a_ch_up),.link_b(b_ch_up),.link_c(c_ch_up),
        .clk_a(clk_a),.clk_c(clk_c),
        .b_rx_data(b_rx_tdata),.b_rx_keep(b_rx_tkeep),.b_rx_last(b_rx_tlast),.b_rx_valid(b_rx_tvalid),
        .c_rx_data(c_rx_tdata),.c_rx_keep(c_rx_tkeep),.c_rx_last(c_rx_tlast),.c_rx_valid(c_rx_tvalid),
        .a_tx_data(a_tx_tdata),.a_tx_keep(a_tx_tkeep),.a_tx_last(a_tx_tlast),.a_tx_valid(a_tx_tvalid),.a_tx_ready(a_tx_tready),
        .c_tx_data(c_tx_tdata),.c_tx_keep(c_tx_tkeep),.c_tx_last(c_tx_tlast),.c_tx_valid(c_tx_tvalid),.c_tx_ready(c_tx_tready),
        .ack_c_frames(ack_c_frames),.accepted_c(accepted_c),.sent_mac(sent_mac),
        .rejected_a(rejected_a),.rejected_c(rejected_c),.out_used(out_used),.out_peak(out_peak),.ingress_used(ingress_used),
        .gmii_rx(gmii_rx), .gmii_dv(gmii_dv), .gmii_rx_err(gmii_rx_err),
        .gmii_tx(gmii_tx), .gmii_en(gmii_en), .gmii_tx_err(gmii_tx_err),
        .opt_rx_data(a_rx_tdata), .opt_rx_keep(a_rx_tkeep), .opt_rx_valid(a_rx_tvalid),
        .opt_rx_last(a_rx_tlast), .opt_tx_data(b_tx_tdata), .opt_tx_keep(b_tx_tkeep),
        .opt_tx_valid(b_tx_tvalid), .opt_tx_last(b_tx_tlast), .opt_tx_ready(b_tx_tready),
        .host_start(host_start), .host_command(host_command), .host_done(host_done),
        .host_busy(host_busy), .host_ready(host_ready), .host_response(host_response),
        .occupancy(occupancy), .tick(tick), .remaining(remaining), .committed(committed),
        .retired(retired), .starts(starts), .ack_frames(ack_frames), .faults(faults),
        .awaddr(awaddr),
        .awlen(awlen),
        .awvalid(awvalid),
        .wdata(wdata),
        .wlast(wlast),
        .wvalid(wvalid),
        .bready(bready),
        .araddr(araddr),
        .arlen(arlen),
        .arvalid(arvalid),
        .rready(rready),
        .awready(awready),
        .wready(wready),
        .bresp(bresp),
        .bvalid(bvalid),
        .arready(arready),
        .rdata(rdata),
        .rresp(rresp),
        .rlast(rlast),
        .rvalid(rvalid)
    );

    relay_ila gate_ila (.clk(clk_b),
        .probe0({b_lane_up,b_ch_up,b_soft_err,b_hard_err,faults[4],b_tx_tready,b_tx_tlast,b_tx_tvalid}),
        .probe1(tick), .probe2(remaining), .probe3(b_tx_tkeep), .probe4(b_tx_tdata));
    relay_ila ddr_ila (.clk(ui_clk),
        .probe0({calibrated,awvalid,awready,wvalid,wready,bvalid,arvalid,rvalid}),
        .probe1({committed,retired}), .probe2(awaddr), .probe3(occupancy),
        .probe4({26'd0,faults[1],bresp,rresp,rlast,araddr}));
    relay_ila l1_ila (.clk(clk_a),
        .probe0({a_lane_up,a_ch_up,a_soft_err,a_hard_err,a_rx_tvalid,a_rx_tlast,faults[0],rst_a}),
        .probe1({ack_frames,rejected_a}),.probe2({24'd0,a_rx_tkeep}),.probe3(ingress_used),.probe4(a_rx_tdata));
    relay_ila l2_ila (.clk(clk_c),
        .probe0({c_lane_up,c_ch_up,c_soft_err,c_hard_err,c_rx_tvalid,c_rx_tlast,faults[2],rst_c}),
        .probe1({accepted_c,rejected_c}),.probe2(ack_c_frames),.probe3(out_used),.probe4(c_rx_tdata));
    relay_ila ge_ila (.clk(clk_mac),
        .probe0({gmii_dv,gmii_rx_err,gmii_en,gmii_tx_err,faults[5],faults[3],2'd0}),
        .probe1({48'd0,gmii_rx,gmii_tx}),.probe2(sent_mac),.probe3(gmii_tx),.probe4(64'd0));
endmodule
