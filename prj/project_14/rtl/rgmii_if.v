// GE1 RGMII wrapper for Kintex UltraScale KU060.
// RX uses the 125 MHz MMCM CLKOUT0 and same-edge pipelined IDDRE1.
// TXD/CTL and forwarded TXC use the same CLKOUT0 and matched ODDRE1s.
// Run the real primitive regression with sim/run_r1_rgmii.tcl.
// The candidate PHY timing assumptions are in xdc/prj14_board.xdc.
`default_nettype none

module rgmii_if #(
    parameter real    PHASE_RX = 90.0,      // clk_125 相对 rxc 的相位（度）
    parameter integer IDLY_PS  = 0          // RX 每 lane 的 IDELAYE3 固定延迟（ps）
) (
    input  wire        clk_ref300,          // 300 MHz 参考（IDELAYCTRL），板级常跑
    input  wire        rst,                 // 高有效；复位 MMCM 与 IDELAYCTRL

    // ---- RGMII 引脚侧（顶层端口，IBUF/OBUF 由综合推断）----
    input  wire        rgmii_rxc,
    input  wire [3:0]  rgmii_rxd,
    input  wire        rgmii_rx_ctl,
    output wire        rgmii_txc,
    output wire [3:0]  rgmii_txd,
    output wire        rgmii_tx_ctl,

    // ---- GMII 侧（SDR 8 位，全部在 gmii_clk 域）----
    output wire        gmii_clk,
    output wire [7:0]  gmii_rxd,
    output wire        gmii_rx_dv,
    output wire        gmii_rx_er,
    input  wire [7:0]  gmii_txd,
    input  wire        gmii_tx_en,
    input  wire        gmii_tx_er,

    // ---- 状态 ----
    output wire        idelay_rdy,
    output wire        mmcm_locked
);

    // -------------------------------------------------------------------------
    // 时钟：rxc -> BUFG -> MMCM -> BUFG
    // -------------------------------------------------------------------------
    wire clk_rxc_bufg;
    wire clkfb_raw, clkfb_bufg;
    wire clk125_raw;
    wire clk_125;
    wire mmcm_locked_i;

    BUFG u_bufg_rxc (.I(rgmii_rxc), .O(clk_rxc_bufg));

    MMCME3_ADV #(
        .BANDWIDTH          ("OPTIMIZED"),
        .CLKFBOUT_MULT_F    (8.0),
        .CLKFBOUT_PHASE     (0.0),
        .CLKIN1_PERIOD      (8.0),          // 125 MHz 输入
        .CLKOUT0_DIVIDE_F   (8.0),          // 1000 / 8 = 125 MHz
        .CLKOUT0_PHASE      (PHASE_RX),
        .DIVCLK_DIVIDE      (1),
        .REF_JITTER1        (0.010),
        .STARTUP_WAIT       ("FALSE")
    ) u_mmcm (
        .CLKIN1   (clk_rxc_bufg),
        .CLKFBIN  (clkfb_bufg),
        .CLKFBOUT (clkfb_raw),
        .CLKOUT0  (clk125_raw),
        .LOCKED   (mmcm_locked_i),
        .PWRDWN   (1'b0),
        .RST      (rst)
    );

    BUFG u_bufg_fb  (.I(clkfb_raw),   .O(clkfb_bufg));
    BUFG u_bufg_125 (.I(clk125_raw),  .O(clk_125));

    assign gmii_clk     = clk_125;
    assign mmcm_locked  = mmcm_locked_i;

    // -------------------------------------------------------------------------
    // IDELAYCTRL（300 MHz 参考，一个设计只许例化一次/时钟区域）
    // -------------------------------------------------------------------------
    wire idelay_rdy_i;
    // SIM_DEVICE 必须显式写成 ULTRASCALE：该参数的默认值是 "7SERIES"，
    // 在 xcku060 上会触发
    //   CRITICAL WARNING: [Netlist 29-345] ... is '7SERIES'; it is being changed
    //   to match the current FPGA architecture, 'ULTRASCALE' ...
    //   Failure to set the SIM_DEVICE appropriately will prevent bitstream generation
    IDELAYCTRL #(
        .SIM_DEVICE ("ULTRASCALE")
    ) u_idelayctrl (
        .REFCLK (clk_ref300),
        .RST    (rst),
        .RDY    (idelay_rdy_i)
    );
    assign idelay_rdy = idelay_rdy_i;

    wire link_ok = mmcm_locked_i & idelay_rdy_i;

    // -------------------------------------------------------------------------
    // RX：5 根 lane 的 IDELAYE3 + IDDRE1
    // -------------------------------------------------------------------------
    wire [4:0] rx_pin = {rgmii_rx_ctl, rgmii_rxd};   // [4]=ctl, [3:0]=rxd
    wire [4:0] rx_dly;
    wire [4:0] rx_q1;
    wire [4:0] rx_q2;

    genvar gi;
    generate
        for (gi = 0; gi < 5; gi = gi + 1) begin : g_rx_lane

            IDELAYE3 #(
                .CASCADE           ("NONE"),
                .DELAY_FORMAT      ("TIME"),
                .DELAY_SRC         ("IDATAIN"),
                .DELAY_TYPE        ("FIXED"),
                .DELAY_VALUE       (IDLY_PS),
                .IS_RST_INVERTED   (1'b0),
                .REFCLK_FREQUENCY  (300.0),
                .SIM_DEVICE        ("ULTRASCALE"),
                .UPDATE_MODE       ("ASYNC")
            ) u_idly (
                .IDATAIN     (rx_pin[gi]),
                .DATAIN      (1'b0),
                .DATAOUT     (rx_dly[gi]),
                .CASC_IN     (1'b0),
                .CASC_OUT    (),
                .CASC_RETURN (),
                .CE          (1'b0),
                .CLK         (clk_ref300),
                .CNTVALUEIN  (9'd0),
                .CNTVALUEOUT (),
                .EN_VTC      (1'b1),
                .INC         (1'b0),
                .LOAD        (1'b0),
                .RST         (1'b0)
            );

            IDDRE1 #(
                .DDR_CLK_EDGE   ("SAME_EDGE_PIPELINED"),
                .IS_C_INVERTED  (1'b0),
                .IS_CB_INVERTED (1'b0)
            ) u_iddr (
                .Q1 (rx_q1[gi]),
                .Q2 (rx_q2[gi]),
                .C  (clk_125),
                .CB (~clk_125),
                .D  (rx_dly[gi]),
                .R   (1'b0)
            );

        end
    endgenerate

    // RGMII 半字节顺序：C 上升沿 = 低半字节，C 下降沿 = 高半字节
    wire [7:0] rx_byte = {rx_q2[3:0], rx_q1[3:0]};

    reg [7:0] gmii_rxd_r;
    reg       gmii_rx_dv_r;
    reg       gmii_rx_er_r;

    always @(posedge clk_125) begin
        gmii_rxd_r   <= rx_byte;
        gmii_rx_dv_r <= rx_q1[4] & link_ok;
        gmii_rx_er_r <= (rx_q1[4] ^ rx_q2[4]) & link_ok;
    end

    assign gmii_rxd   = gmii_rxd_r;
    assign gmii_rx_dv = gmii_rx_dv_r;
    assign gmii_rx_er = gmii_rx_er_r;

    // -------------------------------------------------------------------------
    // TX：每根 lane 一个 ODDRE1；D1 = 上升沿（低半字节），D2 = 下降沿（高半字节）
    // -------------------------------------------------------------------------
    generate
        for (gi = 0; gi < 4; gi = gi + 1) begin : g_tx_lane

            ODDRE1 #(
                .IS_D1_INVERTED (1'b0),
                .IS_D2_INVERTED (1'b0)
            ) u_oddr (
                .D1 (gmii_txd[gi]),         // 低半字节
                .D2 (gmii_txd[gi+4]),       // 高半字节
                .C  (clk_125),
                .SR (1'b0),
                .Q  (rgmii_txd[gi])
            );

        end
    endgenerate

    // 控制脚：上升沿 = TXEN，下降沿 = TXEN XOR TXER
    ODDRE1 #(
        .IS_D1_INVERTED (1'b0),
        .IS_D2_INVERTED (1'b0)
    ) u_oddr_ctl (
        .D1 (gmii_tx_en),
        .D2 (gmii_tx_en ^ gmii_tx_er),
        .C  (clk_125),
        .SR (1'b0),
        .Q  (rgmii_tx_ctl)
    );

    // Keep TXC and TXD on the same routed clock tree. The receiver
    // must provide the calibrated internal skew described in the XDC.
    ODDRE1 #(
        .IS_D1_INVERTED (1'b0),
        .IS_D2_INVERTED (1'b0)
    ) u_oddr_txc (
        .D1 (1'b1),
        .D2 (1'b0),
        .C  (clk_125),
        .SR (1'b0),
        .Q  (rgmii_txc)
    );

endmodule

`default_nettype wire
