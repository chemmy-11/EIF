// =============================================================================
// prj14_mac.v — GMII MAC 薄封装（vendor axis_gmii_rx / axis_gmii_tx）
// -----------------------------------------------------------------------------
// 依赖：vendor/verilog-ethernet/rtl/{axis_gmii_rx,axis_gmii_tx,lfsr}.v
//       提交 77320a9471d19c7dd383914bc049e02d9f4f1ffb（见 VENDOR.md）
//
// 端口表来源（2026-12-03 逐个读文件取得，不是凭记忆）：
//   axis_gmii_rx.v:34-91   DATA_WIDTH=8, USER_WIDTH=(PTP_TS_ENABLE?PTP_TS_WIDTH:0)+1
//                          ⇒ PTP 关闭时 m_axis_tuser 只有 1 位，含义 = 坏帧
//   axis_gmii_tx.v:34-91   同上；s_axis_tuser[0] = 丢帧请求
//
// 两个必须知道的硬约束
//   1. **RX 的 AXIS 输出没有 tready**（axis_gmii_rx.v:55-58 只有 tdata/tvalid/
//      tlast/tuser）。下游必须每拍都能吞字节，不能反压。⇒ 分类器/槽池遇到
//      「槽装不下」时只能**一路丢到 tlast**，不能停。
//   2. RX 输出的 tdata **不含 FCS**（实测，见 docs/VERIFY_prj14_mac_2026-12-03.md）：
//      4 个长度的正向用例捕捉长度 cap_cnt 都恰好等于载荷长度（64/60/1200/1472），
//      tlast 落在载荷最后一字节，tuser 在同拍给出该帧的校验结论
//      （axis_gmii_rx.v:213-229 用 d0..d3 的 4 字节与 ~crc_next 比较后直接丢弃）。
//      ⇒ 下游分类器**不要**再扣 4 字节；只要看 tuser 决定是否采纳整帧。
//      注意这与「读代码猜出来的『tdata 含 FCS』相反」——以实测为准。
//
// 本封装只做接线 + 把 clk_enable/mii_select 固定成 1000BASE-T GMII 的取值，
// 故意不加计数器（计数器属于 prj14_counters，避免状态脉冲被封装吃掉）。
// =============================================================================
`default_nettype none

module prj14_mac #(
    parameter [7:0] IFG             = 8'd12,   // 最小帧间隔（字节）
    parameter       ENABLE_PADDING  = 1,       // 不足 64 字节自动补零
    parameter integer MIN_FRAME_LEN = 64
) (
    input  wire        clk,                    // 125 MHz（= rgmii_if 的 gmii_clk）
    input  wire        rst,

    // ---- GMII 侧（SDR 8 位，与 rgmii_if 的 gmii_* 直连）----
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

    // ---- 运行时配置（首版由 VIO / 参数驱动）----
    input  wire        cfg_rx_enable,
    input  wire        cfg_tx_enable,

    // ---- 状态脉冲（供 prj14_counters 计数）----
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
        .mii_select       (1'b0),              // 0 = GMII（8 位），不是 MII
        .cfg_rx_enable    (cfg_rx_enable),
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
        .cfg_tx_enable      (cfg_tx_enable),
        .start_packet       (tx_start_packet),
        .error_underflow    (tx_error_underflow)
    );

endmodule

`default_nettype wire
