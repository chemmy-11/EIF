//=============================================================================
// relay3_mac.v — GMII MAC 薄封装（vendor axis_gmii_rx / axis_gmii_tx）
//-----------------------------------------------------------------------------
// 派生自 prj14 的 rtl/prj14_mac.v（同一次取件，2026-12-05），只做两件事：
//   1) 模块改名 relay3_mac、去掉运行时 cfg_* 端口（本设计常开，恒 1）；
//   2) 端口注释按 prj15 语义重写。
// 逻辑与 vendor 版本一字未改 —— prj14 r2 已实板验证过这套 MAC（含 FCS 丢弃/
// 补零/preamble 生成），不在这里重写。
//
// 依赖：vendor/verilog-ethernet/rtl/{axis_gmii_rx,axis_gmii_tx,lfsr}.v
//       提交 77320a9471d19c7dd383914bc049e02d9f4f1ffb（见 VENDOR.md）
//
// 两个必须知道的硬约束（prj14 实测记录，见 prj14_mac.v 文件头）
//   1. RX 的 AXIS 输出**没有 tready**：下游必须每拍都能吞字节，不能反压。
//   2. RX 输出的 tdata **不含 FCS**；tuser 在 tlast 同拍给出坏帧结论。
//=============================================================================
`default_nettype none

module relay3_mac #(
    parameter [7:0] IFG             = 8'd12,   // 最小帧间隔（字节）
    parameter       ENABLE_PADDING  = 1,       // 不足 64 字节自动补零
    parameter integer MIN_FRAME_LEN = 64
) (
    input  wire        clk,                    // 125 MHz（gmii_rx_clk）
    input  wire        rst,

    // ---- GMII 侧（SDR 8 位）----
    input  wire [7:0]  gmii_rxd,
    input  wire        gmii_rx_dv,
    input  wire        gmii_rx_er,
    output wire [7:0]  gmii_txd,
    output wire        gmii_tx_en,
    output wire        gmii_tx_er,

    // ---- RX AXIS（无 tready：下游必须常吞）----
    output wire [7:0]  rx_tdata,
    output wire        rx_tvalid,
    output wire        rx_tlast,
    output wire        rx_tuser,               // 1 = 坏帧（含 FCS 错）

    // ---- TX AXIS（有反压）----
    input  wire [7:0]  tx_tdata,
    input  wire        tx_tvalid,
    output wire        tx_tready,
    input  wire        tx_tlast,
    input  wire        tx_tuser,               // 1 = 请求丢弃本帧

    // ---- 状态脉冲（供计数）----
    output wire        rx_start_packet,
    output wire        rx_error_bad_frame,
    output wire        rx_error_bad_fcs,
    output wire        tx_start_packet,
    output wire        tx_error_underflow
);

    // -------------------------------------------------------------------------
    // RX：GMII → AXIS
    // -------------------------------------------------------------------------
    axis_gmii_rx #(
        .DATA_WIDTH    (8),
        .PTP_TS_ENABLE (0),
        .PTP_TS_WIDTH  (96)
    ) u_rx (
        .clk              (clk),
        .rst              (rst),
        .gmii_rxd         (gmii_rxd),
        .gmii_rx_dv       (gmii_rx_dv),
        .gmii_rx_er       (gmii_rx_er),
        .m_axis_tdata     (rx_tdata),
        .m_axis_tvalid    (rx_tvalid),
        .m_axis_tlast     (rx_tlast),
        .m_axis_tuser     (rx_tuser),
        .ptp_ts           (96'd0),
        .clk_enable       (1'b1),              // 1000 Mb/s：每拍都是有效字节
        .mii_select       (1'b0),              // 0 = GMII（8 位）
        .cfg_rx_enable    (1'b1),
        .start_packet     (rx_start_packet),
        .error_bad_frame  (rx_error_bad_frame),
        .error_bad_fcs    (rx_error_bad_fcs)
    );

    // -------------------------------------------------------------------------
    // TX：AXIS → GMII
    // -------------------------------------------------------------------------
    axis_gmii_tx #(
        .DATA_WIDTH         (8),
        .ENABLE_PADDING     (ENABLE_PADDING),
        .MIN_FRAME_LENGTH   (MIN_FRAME_LEN),
        .PTP_TS_ENABLE      (0),
        .PTP_TS_CTRL_IN_TUSER (0)
    ) u_tx (
        .clk                (clk),
        .rst                (rst),
        .s_axis_tdata       (tx_tdata),
        .s_axis_tvalid      (tx_tvalid),
        .s_axis_tready      (tx_tready),
        .s_axis_tlast       (tx_tlast),
        .s_axis_tuser       (tx_tuser),
        .gmii_txd           (gmii_txd),
        .gmii_tx_en         (gmii_tx_en),
        .gmii_tx_er         (gmii_tx_er),
        .ptp_ts             (96'd0),
        .m_axis_ptp_ts      (),
        .m_axis_ptp_ts_tag  (),
        .m_axis_ptp_ts_valid(),
        .clk_enable         (1'b1),
        .mii_select         (1'b0),
        .cfg_ifg            (IFG),
        .cfg_tx_enable      (1'b1),
        .start_packet       (tx_start_packet),
        .error_underflow    (tx_error_underflow)
    );

endmodule

`default_nettype wire
