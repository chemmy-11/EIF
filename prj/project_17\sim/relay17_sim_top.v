// =============================================================================
// relay17_sim_top.v -- prj17 数据面仿真顶层（无 IP：MIG 用行为级 AXI RAM，
// Aurora 用 AXIS 端口，GMII 直连不经 RGMII PHY）
// -----------------------------------------------------------------------------
// 与 relay17_top 的连接关系、CDC 结构、门控位置保持一致，唯一差别是：
//   · MIG ddr4_0        → relay17_axi_ram（行为级，功能等价于 AXI4 从机）
//   · Aurora 核         → 直接引出 AXIS 端口（对端由 TB 驱动/监视）
//   · gmii_to_rgmii     → 旁路（TB 直接驱动 gmii_rxd，观察 gmii_txd）
//   · MicroBlaze/BD     → 旁路（TB 直接驱动 cfg_* 与脉冲）
// 目的：R2（DDR 帧队列全路径）、R3（端口/容量/路由隔离）、R4（门控与控制）。
// =============================================================================
`timescale 1ns / 1ps

module relay17_sim_top (
    input  wire        clk_a,
    input  wire        clk_b,
    input  wire        clk_c,
    input  wire        clk_mac,
    input  wire        ui_clk,
    input  wire        clk_100m,
    input  wire        rst_n,

    // SFPA RX（对端 → 本板）
    input  wire [63:0] a_rx_tdata,
    input  wire [7:0]  a_rx_tkeep,
    input  wire        a_rx_tlast,
    input  wire        a_rx_tvalid,
    // SFPB TX（本板 → L2）
    output wire [63:0] b_tx_tdata,
    output wire [7:0]  b_tx_tkeep,
    output wire        b_tx_tlast,
    output wire        b_tx_tvalid,
    input  wire        b_tx_tready,
    // SFPB RX（L2 → 本板，反向 ACK）
    input  wire [63:0] b_rx_tdata,
    input  wire [7:0]  b_rx_tkeep,
    input  wire        b_rx_tlast,
    input  wire        b_rx_tvalid,
    // SFPA TX（本板 → 源板）
    output wire [63:0] a_tx_tdata,
    output wire [7:0]  a_tx_tkeep,
    output wire        a_tx_tlast,
    output wire        a_tx_tvalid,
    input  wire        a_tx_tready,
    // SFPC RX（L2 → 本板，正向出口）
    input  wire [63:0] c_rx_tdata,
    input  wire [7:0]  c_rx_tkeep,
    input  wire        c_rx_tlast,
    input  wire        c_rx_tvalid,
    // SFPC TX（本板 → L2，反向 ACK）
    output wire [63:0] c_tx_tdata,
    output wire [7:0]  c_tx_tkeep,
    output wire        c_tx_tlast,
    output wire        c_tx_tvalid,
    input  wire        c_tx_tready,

    // GE1 GMII
    input  wire [7:0]  gmii_rxd,
    input  wire        gmii_rx_dv,
    input  wire        gmii_rx_er,
    output wire [7:0]  gmii_txd,
    output wire        gmii_tx_en,
    output wire        gmii_tx_er,

    // 控制（TB 直接驱动，模拟 AXI-Lite 提交后的结果）
    input  wire [15:0] cfg_run_id,
    input  wire [15:0] cfg_txn_id,
    input  wire [31:0] cfg_open_ms,
    input  wire [31:0] cfg_budget_ticks,
    input  wire [31:0] cfg_guard_ticks,
    input  wire        p_open,      // 单周期脉冲（clk_100m 域）
    input  wire        p_close,
    input  wire        p_reset,
    input  wire        p_clear,
    input  wire        inject_bresp_err,

    // 观测
    output wire        gate_active,
    output wire [31:0] remain_ticks,
    output wire [31:0] applied_tick,
    output wire        applied_valid,
    output wire [15:0] free_slots,
    output wire [15:0] peak_used,
    output wire [31:0] wr_frames,
    output wire [31:0] rd_frames,
    output wire [31:0] wr_drops,
    output wire [31:0] bresp_err,
    output wire [31:0] ddr_wr_beats,
    output wire [31:0] ddr_rd_beats,
    output wire [31:0] ack_frames,
    output wire [31:0] outlet_frames
);

    // ---------------- 复位同步 ----------------
    reg [1:0] ra, rb, rc, rm, rui;
    always @(posedge clk_a or negedge rst_n) if (!rst_n) ra <= 2'b00; else ra <= {ra[0], 1'b1};
    always @(posedge clk_b or negedge rst_n) if (!rst_n) rb <= 2'b00; else rb <= {rb[0], 1'b1};
    always @(posedge clk_c or negedge rst_n) if (!rst_n) rc <= 2'b00; else rc <= {rc[0], 1'b1};
    always @(posedge clk_mac or negedge rst_n) if (!rst_n) rm <= 2'b00; else rm <= {rm[0], 1'b1};
    always @(posedge ui_clk or negedge rst_n) if (!rst_n) rui <= 2'b00; else rui <= {rui[0], 1'b1};

    wire rst_a_n = ra[1], rst_b_n = rb[1], rst_c_n = rc[1], rst_mac_n = rm[1];
    wire ui_rst_n = rui[1];

    // ??????????????????????????
    wire p_open_b, p_close_b, p_reset_b, p_clear_b;
    wire p_reset_ui;
    wire gate_start_permit, gate_permit_ack;

    // ---------------- 正向：SFPA RX → DDR → SFPB TX ----------------
    wire [72:0] ddr_in_dout;
    wire        ddr_in_empty, ddr_in_full, ddr_in_rd_en;

    xpm_fifo_async #(
        .FIFO_MEMORY_TYPE ("block"), .FIFO_READ_LATENCY(0), .FIFO_WRITE_DEPTH(1024),
        .READ_MODE("fwft"), .WRITE_DATA_WIDTH(73), .READ_DATA_WIDTH(73), .CDC_SYNC_STAGES(4)
    ) u_fifo_a2ddr (
        .rst        (~(rst_a_n & ui_rst_n)),
        .wr_clk     (clk_a), .wr_en(a_rx_tvalid),
        .din        ({a_rx_tlast, a_rx_tkeep, a_rx_tdata}),
        .full       (ddr_in_full), .wr_rst_busy(),
        .rd_clk     (ui_clk), .rd_en(ddr_in_rd_en),
        .dout       (ddr_in_dout), .empty(ddr_in_empty), .rd_rst_busy()
    );

    wire        wr_alloc_req, wr_alloc_ok, wr_reclaim_valid;
    wire [7:0]  wr_alloc_slot, wr_reclaim_slot;
    wire        wr_desc_valid, wr_desc_ready;
    wire [95:0] wr_desc_data;

    wire [3:0]  awid;   wire [31:0] awaddr; wire [7:0] awlen;
    wire [2:0]  awsize; wire [1:0]  awburst; wire awlock; wire [3:0] awcache;
    wire [2:0]  awprot; wire [3:0]  awqos;  wire awvalid, awready;
    wire [511:0] wdata; wire [63:0] wstrb; wire wlast, wvalid, wready;
    wire [3:0]  bid;    wire [1:0]  bresp;  wire bvalid, bready;
    wire [3:0]  arid;   wire [31:0] araddr; wire [7:0] arlen;
    wire [2:0]  arsize; wire [1:0]  arburst; wire arlock; wire [3:0] arcache;
    wire [2:0]  arprot; wire [3:0]  arqos;  wire arvalid, arready;
    wire [511:0] rdata; wire [1:0]  rresp;  wire rlast, rvalid, rready;

    relay17_ddr_wr u_ddr_wr (
        .clk(ui_clk), .rstn(ui_rst_n),
        .s_tdata(ddr_in_dout[63:0]), .s_tkeep(ddr_in_dout[71:64]),
        .s_tlast(ddr_in_dout[72]), .s_tvalid(~ddr_in_empty), .s_tready(ddr_in_rd_en),
        .tag_run(cfg_run_id), .tag_txn(cfg_txn_id),
        .alloc_req(wr_alloc_req), .alloc_ok(wr_alloc_ok), .alloc_slot(wr_alloc_slot),
        .reclaim_valid(wr_reclaim_valid), .reclaim_slot(wr_reclaim_slot),
        .desc_valid(wr_desc_valid), .desc_ready(wr_desc_ready), .desc_data(wr_desc_data),
        .m_axi_awid(awid), .m_axi_awaddr(awaddr), .m_axi_awlen(awlen),
        .m_axi_awsize(awsize), .m_axi_awburst(awburst), .m_axi_awlock(awlock),
        .m_axi_awcache(awcache), .m_axi_awprot(awprot), .m_axi_awqos(awqos),
        .m_axi_awvalid(awvalid), .m_axi_awready(awready),
        .m_axi_wdata(wdata), .m_axi_wstrb(wstrb), .m_axi_wlast(wlast),
        .m_axi_wvalid(wvalid), .m_axi_wready(wready),
        .m_axi_bid(bid), .m_axi_bresp(bresp), .m_axi_bvalid(bvalid), .m_axi_bready(bready),
        .cnt_frames(wr_frames), .cnt_drops(wr_drops), .cnt_bresp_err(bresp_err),
        .cnt_bytes(), .cnt_keep_err(), .busy()
    );

    wire        rd_reclaim_valid;
    wire [7:0]  rd_reclaim_slot;

    relay17_slot_pool #(.SLOT_COUNT(128), .SLOT_BYTES(2048)) u_pool (
        .clk(ui_clk), .rstn(ui_rst_n),
        .clr_pulse(p_reset_ui),
        .alloc_req(wr_alloc_req), .alloc_ok(wr_alloc_ok), .alloc_slot(wr_alloc_slot),
        .reclaim_valid(wr_reclaim_valid), .reclaim_slot(wr_reclaim_slot),
        .reclaim_valid_b(rd_reclaim_valid), .reclaim_slot_b(rd_reclaim_slot),
        .reclaim_ready(),
        .free_slots(free_slots), .peak_used(peak_used),
        .total_frames(), .total_reclaimed()
    );

    wire        descfifo_empty, descfifo_full, rd_desc_ready;    wire        desc_avail_b;      // ui_clk ?"?????"? xpm_cdc_single ??? clk_b

    wire [95:0] descfifo_dout;

    xpm_fifo_sync #(
        .FIFO_MEMORY_TYPE("block"), .FIFO_READ_LATENCY(0), .FIFO_WRITE_DEPTH(256),
        .READ_MODE("fwft"), .WRITE_DATA_WIDTH(96), .READ_DATA_WIDTH(96)
    ) u_desc_fifo (
        .rst(~ui_rst_n), .wr_clk(ui_clk),
        .wr_en(wr_desc_valid & ~descfifo_full), .din(wr_desc_data), .full(descfifo_full),
        .wr_rst_busy(),
        .rd_en(rd_desc_ready), .dout(descfifo_dout), .empty(descfifo_empty), .rd_rst_busy()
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


    wire        rd_start_req, rd_start_ack;
    wire [63:0] rd_o_tdata;
    wire [7:0]  rd_o_tkeep;
    wire        rd_o_tlast, rd_o_tvalid, rd_o_tready;

    relay17_ddr_rd u_ddr_rd (
        .clk(ui_clk), .rstn(ui_rst_n),
        .desc_valid(~descfifo_empty), .desc_ready(rd_desc_ready), .desc_data(descfifo_dout),
        .start_req(rd_start_req), .start_ack(rd_start_ack),
        .reclaim_valid(rd_reclaim_valid), .reclaim_slot(rd_reclaim_slot),
        .m_axi_arid(arid), .m_axi_araddr(araddr), .m_axi_arlen(arlen),
        .m_axi_arsize(arsize), .m_axi_arburst(arburst), .m_axi_arlock(arlock),
        .m_axi_arcache(arcache), .m_axi_arprot(arprot), .m_axi_arqos(arqos),
        .m_axi_arvalid(arvalid), .m_axi_arready(arready),
        .m_axi_rdata(rdata), .m_axi_rresp(rresp), .m_axi_rlast(rlast),
        .m_axi_rvalid(rvalid), .m_axi_rready(rready),
        .o_tdata(rd_o_tdata), .o_tkeep(rd_o_tkeep), .o_tlast(rd_o_tlast),
        .o_tvalid(rd_o_tvalid), .o_tready(rd_o_tready),
        .cnt_frames(rd_frames), .cnt_bytes(), .cnt_err(), .busy()
    );

    // AXI RAM（替代 MIG）
    relay17_axi_ram #(.MEM_BYTES(262144)) u_ram (
        .clk(ui_clk), .rstn(ui_rst_n),
        .awid(awid), .awaddr(awaddr), .awlen(awlen), .awsize(awsize),
        .awburst(awburst), .awvalid(awvalid), .awready(awready),
        .wdata(wdata), .wstrb(wstrb), .wlast(wlast), .wvalid(wvalid), .wready(wready),
        .bid(bid), .bresp(bresp), .bvalid(bvalid), .bready(bready),
        .arid(arid), .araddr(araddr), .arlen(arlen), .arsize(arsize),
        .arburst(arburst), .arvalid(arvalid), .arready(arready),
        .rdata(rdata), .rresp(rresp), .rlast(rlast), .rvalid(rvalid), .rready(rready),
        .inject_err(inject_bresp_err),
        .wr_beats(ddr_wr_beats), .rd_beats(ddr_rd_beats),
        .wr_bursts(), .rd_bursts(), .wr_bytes(), .rd_bytes()
    );

    wire [72:0] out_dout;
    wire        out_empty, out_full, out_rd_en;

    xpm_fifo_async #(
        .FIFO_MEMORY_TYPE("block"), .FIFO_READ_LATENCY(0), .FIFO_WRITE_DEPTH(1024),
        .READ_MODE("fwft"), .WRITE_DATA_WIDTH(73), .READ_DATA_WIDTH(73), .CDC_SYNC_STAGES(4)
    ) u_fifo_out (
        .rst(~(rb[1] & ui_rst_n)), .wr_clk(ui_clk),
        .wr_en(rd_o_tvalid & ~out_full), .din({rd_o_tlast, rd_o_tkeep, rd_o_tdata}),
        .full(out_full), .wr_rst_busy(),
        .rd_clk(clk_b), .rd_en(out_rd_en), .dout(out_dout),
        .empty(out_empty), .rd_rst_busy()
    );
    assign rd_o_tready = ~out_full;

    reg tx_in_flight;
    always @(posedge clk_b or negedge rst_b_n) begin
        if (!rst_b_n) tx_in_flight <= 1'b0;
        else if (!out_empty && b_tx_tready) tx_in_flight <= ~out_dout[72];
    end
    wire tx_idle = out_empty & ~tx_in_flight;
    assign out_rd_en = (!out_empty) & b_tx_tready;

    assign b_tx_tvalid = !out_empty;
    assign b_tx_tdata  = out_dout[63:0];
    assign b_tx_tkeep  = out_dout[71:64];
    assign b_tx_tlast  = out_dout[72];

    // ---------------- 控制脉冲跨域 ----------------
    xpm_cdc_pulse #(.DEST_SYNC_FF(4), .INIT_SYNC_FF(0), .REG_OUTPUT(1), .RST_USED(1), .SIM_ASSERT_CHK(0))
        u_po (.src_clk(clk_100m), .src_pulse(p_open),  .dest_clk(clk_b),  .src_rst(~rst_n), .dest_rst(~rst_b_n), .dest_pulse(p_open_b));
    xpm_cdc_pulse #(.DEST_SYNC_FF(4), .INIT_SYNC_FF(0), .REG_OUTPUT(1), .RST_USED(1), .SIM_ASSERT_CHK(0))
        u_pc (.src_clk(clk_100m), .src_pulse(p_close), .dest_clk(clk_b),  .src_rst(~rst_n), .dest_rst(~rst_b_n), .dest_pulse(p_close_b));
    xpm_cdc_pulse #(.DEST_SYNC_FF(4), .INIT_SYNC_FF(0), .REG_OUTPUT(1), .RST_USED(1), .SIM_ASSERT_CHK(0))
        u_pr (.src_clk(clk_100m), .src_pulse(p_reset), .dest_clk(clk_b),  .src_rst(~rst_n), .dest_rst(~rst_b_n), .dest_pulse(p_reset_b));
    xpm_cdc_pulse #(.DEST_SYNC_FF(4), .INIT_SYNC_FF(0), .REG_OUTPUT(1), .RST_USED(1), .SIM_ASSERT_CHK(0))
        u_pk (.src_clk(clk_100m), .src_pulse(p_clear), .dest_clk(clk_b),  .src_rst(~rst_n), .dest_rst(~rst_b_n), .dest_pulse(p_clear_b));
    xpm_cdc_pulse #(.DEST_SYNC_FF(4), .INIT_SYNC_FF(1), .REG_OUTPUT(1), .RST_USED(1), .SIM_ASSERT_CHK(0))
        u_pu (.src_clk(clk_100m), .src_pulse(p_reset), .dest_clk(ui_clk), .src_rst(~rst_n), .dest_rst(~ui_rst_n), .dest_pulse(p_reset_ui));
    initial begin
        // 无脉冲时保持低（xpm_cdc_pulse 需要驱动源）
    end

    relay17_gate #(.CLK_HZ(156_250_000)) u_gate (
        .clk(clk_b), .rstn(rst_b_n),
        .cfg_open_pulse(p_open_b), .cfg_open_ms(cfg_open_ms),
        .cfg_budget_ticks(cfg_budget_ticks), .cfg_guard_ticks(cfg_guard_ticks),
        .cfg_close_pulse(p_close_b), .cfg_reset_pulse(p_reset_b),
        .cfg_clear_pulse(p_clear_b),
        .frame_ready(desc_avail_b), .tx_idle(tx_idle), .frame_in_flight(tx_in_flight),
        .start_permit(gate_start_permit), .permit_ack(gate_permit_ack),
        .applied_tick(applied_tick), .applied_valid(applied_valid), .cnt_applied(),
        .gate_active(gate_active), .remain_ticks(remain_ticks), .tick_now(),
        .cnt_open(), .cnt_close(), .cnt_violation(), .cnt_reject_budget(), .clock_hz()
    );

    xpm_cdc_handshake #(
        .DEST_EXT_HSK(1), .DEST_SYNC_FF(4), .INIT_SYNC_FF(1),
        .SIM_ASSERT_CHK(0), .SRC_SYNC_FF(4), .WIDTH(1)
    ) u_hs (
        .src_clk(clk_b), .src_in(1'b1), .src_send(gate_start_permit),
        .src_rcv(gate_permit_ack),
        .dest_clk(ui_clk), .dest_req(rd_start_req), .dest_ack(rd_start_ack), .dest_out()
    );

    // ---------------- 反向：SFPB RX → SFPA TX ----------------
    wire [72:0] ack_dout;
    wire        ack_empty, ack_full, ack_rd_en;

    xpm_fifo_async #(
        .FIFO_MEMORY_TYPE("block"), .FIFO_READ_LATENCY(0), .FIFO_WRITE_DEPTH(512),
        .READ_MODE("fwft"), .WRITE_DATA_WIDTH(73), .READ_DATA_WIDTH(73), .CDC_SYNC_STAGES(4)
    ) u_fifo_ack (
        .rst(~(rst_a_n & rst_b_n)), .wr_clk(clk_b), .wr_en(b_rx_tvalid),
        .din({b_rx_tlast, b_rx_tkeep, b_rx_tdata}), .full(ack_full), .wr_rst_busy(),
        .rd_clk(clk_a), .rd_en(ack_rd_en), .dout(ack_dout),
        .empty(ack_empty), .rd_rst_busy()
    );
    assign ack_rd_en   = (!ack_empty) & a_tx_tready;
    assign a_tx_tvalid = !ack_empty;
    assign a_tx_tdata  = ack_dout[63:0];
    assign a_tx_tkeep  = ack_dout[71:64];
    assign a_tx_tlast  = ack_dout[72];

    // ---------------- GE1 链路 ----------------
    wire [7:0] mac_rx_data, mac_tx_data;
    wire       mac_rx_valid, mac_rx_last, mac_rx_user;
    wire       mac_tx_valid, mac_tx_ready, mac_tx_last;
    wire       mac_rx_start, mac_rx_bad_frame, mac_rx_bad_fcs, mac_tx_start, mac_tx_underflow;

    relay3_mac u_mac (
        .clk(clk_mac), .rst(~rst_mac_n),
        .gmii_rxd(gmii_rxd), .gmii_rx_dv(gmii_rx_dv), .gmii_rx_er(gmii_rx_er),
        .gmii_txd(gmii_txd), .gmii_tx_en(gmii_tx_en), .gmii_tx_er(gmii_tx_er),
        .rx_tdata(mac_rx_data), .rx_tvalid(mac_rx_valid), .rx_tlast(mac_rx_last),
        .rx_tuser(mac_rx_user),
        .tx_tdata(mac_tx_data), .tx_tvalid(mac_tx_valid), .tx_tready(mac_tx_ready),
        .tx_tlast(mac_tx_last), .tx_tuser(1'b0),
        .rx_start_packet(mac_rx_start), .rx_error_bad_frame(mac_rx_bad_frame),
        .rx_error_bad_fcs(mac_rx_bad_fcs), .tx_start_packet(mac_tx_start),
        .tx_error_underflow(mac_tx_underflow)
    );

    // sop ????????????prj15 relay3_core.v:158-165 ???????
    // ???????????????? rx_start_packet?
    reg  rx_in_frame;
    wire rx_sop = mac_rx_valid & ~rx_in_frame;
    wire rx_eop = mac_rx_valid & mac_rx_last;
    always @(posedge clk_mac or negedge rst_mac_n) begin
        if (!rst_mac_n) rx_in_frame <= 1'b0;
        else if (mac_rx_valid) rx_in_frame <= ~mac_rx_last;
    end

    wire [7:0] rxb_data;
    wire       rxb_valid, rxb_sop, rxb_eop, rxb_bad, rxb_ready;

    relay3_rx_buf #(.DEPTH(2048)) u_rxbuf (
        .clk(clk_mac), .rst_n(rst_mac_n),
        .s_valid(mac_rx_valid), .s_data(mac_rx_data), .s_sop(rx_sop), .s_eop(rx_eop),
        .s_bad(mac_rx_user),
        .m_valid(rxb_valid), .m_data(rxb_data), .m_sop(rxb_sop), .m_eop(rxb_eop),
        .m_bad(rxb_bad), .m_ready(rxb_ready),
        .o_frames(), .o_drop_frames(), .o_bytes()
    );

    wire ext_s_ready, ext_s_valid;
    wire ext_m_valid, ext_m_sop, ext_m_eop;
    wire [7:0] ext_m_data;

    assign ext_s_valid = rxb_valid & ~rxb_bad;
    assign rxb_ready   = rxb_bad ? 1'b1 : ext_s_ready;

    ipv4_packet_extract #(.MAX_IP_LEN(16'd1500), .BOARD_MAC(48'h02_00_00_00_0B_01)) u_extract (
        .clk(clk_mac), .rst_n(rst_mac_n),
        .s_valid(ext_s_valid), .s_ready(ext_s_ready), .s_data(rxb_data),
        .s_sop(rxb_sop), .s_eop(rxb_eop),
        .m_valid(ext_m_valid), .m_ready(1'b1), .m_data(ext_m_data),
        .m_sop(ext_m_sop), .m_eop(ext_m_eop),
        .m_ip_src(), .m_ip_dst(), .m_total_len(), .m_ip_id(), .m_csum(),
        .m_proto(), .m_ttl(), .m_tos(), .m_ihl(), .m_ip_flags(), .m_frag_off(),
        .m_is_fragment(), .o_frame_pulse(), .o_parse_pulse(), .o_drop_pulse(), .o_drop_reason()
    );

    wire [63:0] pack_tdata;
    wire [7:0]  pack_tkeep;
    wire        pack_tlast, pack_tvalid;
    wire [15:0] pack_frames;
    wire        pack_ovf;

    axis_word_pack u_pack (
        .clk(clk_mac), .rst(~rst_mac_n),
        .in_data(ext_m_data), .in_valid(ext_m_valid),
        .m_tdata(pack_tdata), .m_tkeep(pack_tkeep), .m_tlast(pack_tlast),
        .m_tvalid(pack_tvalid), .m_tready(1'b1),
        .o_frame_cnt(pack_frames), .o_overflow(pack_ovf)
    );

    wire [72:0] rev_dout;
    wire        rev_empty, rev_full, rev_rd_en;

    xpm_fifo_async #(
        .FIFO_MEMORY_TYPE("block"), .FIFO_READ_LATENCY(0), .FIFO_WRITE_DEPTH(512),
        .READ_MODE("fwft"), .WRITE_DATA_WIDTH(73), .READ_DATA_WIDTH(73), .CDC_SYNC_STAGES(4)
    ) u_fifo_rev (
        .rst(~(rst_c_n & rst_mac_n)), .wr_clk(clk_mac),
        .wr_en(pack_tvalid & ~rev_full), .din({pack_tlast, pack_tkeep, pack_tdata}),
        .full(rev_full), .wr_rst_busy(),
        .rd_clk(clk_c), .rd_en(rev_rd_en), .dout(rev_dout),
        .empty(rev_empty), .rd_rst_busy()
    );
    assign rev_rd_en   = (!rev_empty) & c_tx_tready;
    assign c_tx_tvalid = !rev_empty;
    assign c_tx_tdata  = rev_dout[63:0];
    assign c_tx_tkeep  = rev_dout[71:64];
    assign c_tx_tlast  = rev_dout[72];

    // ---------------- 出口：SFPC RX → GE1 TX ----------------
    wire [72:0] outlet_dout;
    wire        outlet_empty, outlet_full, outlet_rd_en;

    xpm_fifo_async #(
        .FIFO_MEMORY_TYPE("block"), .FIFO_READ_LATENCY(0), .FIFO_WRITE_DEPTH(1024),
        .READ_MODE("fwft"), .WRITE_DATA_WIDTH(73), .READ_DATA_WIDTH(73), .CDC_SYNC_STAGES(4)
    ) u_fifo_outlet (
        .rst(~(rst_c_n & rst_mac_n)), .wr_clk(clk_c), .wr_en(c_rx_tvalid),
        .din({c_rx_tlast, c_rx_tkeep, c_rx_tdata}), .full(outlet_full), .wr_rst_busy(),
        .rd_clk(clk_mac), .rd_en(outlet_rd_en), .dout(outlet_dout),
        .empty(outlet_empty), .rd_rst_busy()
    );

    wire [7:0] up_data;
    wire       up_valid, up_sop, up_eop, up_ready;

    axis_word_unpack_f u_unpack (
        .clk(clk_mac), .rst(~rst_mac_n),
        .s_tdata(outlet_dout[63:0]), .s_tkeep(outlet_dout[71:64]),
        .s_tlast(outlet_dout[72]), .s_tvalid(~outlet_empty), .s_tready(outlet_rd_en),
        .m_data(up_data), .m_valid(up_valid), .m_sop(up_sop), .m_eop(up_eop),
        .m_ready(up_ready), .o_frames(), .o_bytes(), .o_bad_keep()
    );

    wire [7:0] rw_data;
    wire       rw_valid, rw_sop, rw_eop, rw_ready;

    relay3_rewrap #(.SRC_MAC(48'h02_00_00_00_0B_01), .DST_MAC(48'hA8_2B_DD_76_DF_A2)) u_rewrap (
        .clk(clk_mac), .rst_n(rst_mac_n),
        .s_valid(up_valid), .s_ready(up_ready), .s_data(up_data),
        .s_sop(up_sop), .s_eop(up_eop),
        .m_valid(rw_valid), .m_data(rw_data), .m_sop(rw_sop), .m_eop(rw_eop),
        .m_ready(rw_ready)
    );

    assign rw_ready     = mac_tx_ready;
    assign mac_tx_data  = rw_data;
    assign mac_tx_valid = rw_valid;
    assign mac_tx_last  = rw_eop;

    // ---------------- 计数 ----------------
    reg [31:0] ack_cnt, outlet_cnt;
    always @(posedge clk_a or negedge rst_a_n)
        if (!rst_a_n) ack_cnt <= 0; else if (a_tx_tvalid && a_tx_tready && a_tx_tlast) ack_cnt <= ack_cnt + 1;
    always @(posedge clk_mac or negedge rst_mac_n)
        if (!rst_mac_n) outlet_cnt <= 0; else if (rw_valid && mac_tx_ready && rw_eop) outlet_cnt <= outlet_cnt + 1;
    assign ack_frames = ack_cnt;
    assign outlet_frames = outlet_cnt;

endmodule
