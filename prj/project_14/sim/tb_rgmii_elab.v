`timescale 1ns/1ps
// Elaboration + primitive-configuration bench for rgmii_if.
// Purpose: prove the primitive instances (MMCME4_ADV divider set, IDELAYCTRL 200MHz,
// IDELAYE3 fixed ps, IDDRE1/ODDRE1 DDR) elaborate and that the behavioural unisim
// models actually LOCK / assert RDY. It does NOT check RGMII data pairing.
module tb_rgmii_elab;

    reg rxc = 1'b0;
    always #4.0 rxc = ~rxc;             // 125 MHz (8.000 ns)
    reg ref300 = 1'b0;
    always #1.6667 ref300 = ~ref300;    // 300 MHz (3.334 ns)

    reg        rst    = 1'b1;
    reg  [3:0] rxd    = 4'd0;
    reg        rx_ctl = 1'b0;
    wire       txc;
    wire [3:0] txd;
    wire       tx_ctl;
    wire       gclk;
    wire [7:0] grxd;
    wire       gdv, ger;
    wire       idly_rdy, locked;
    reg  [7:0] gtxd   = 8'd0;
    reg        gtxen  = 1'b0;
    reg        gtxer  = 1'b0;

    rgmii_if #(.PHASE_RX(90.0), .IDLY_PS(0)) u_dut (
        .clk_ref300   (ref300),
        .rst          (rst),
        .rgmii_rxc    (rxc),
        .rgmii_rxd    (rxd),
        .rgmii_rx_ctl (rx_ctl),
        .rgmii_txc    (txc),
        .rgmii_txd    (txd),
        .rgmii_tx_ctl (tx_ctl),
        .gmii_clk     (gclk),
        .gmii_rxd     (grxd),
        .gmii_rx_dv   (gdv),
        .gmii_rx_er   (ger),
        .gmii_txd     (gtxd),
        .gmii_tx_en   (gtxen),
        .gmii_tx_er   (gtxer),
        .idelay_rdy   (idly_rdy),
        .mmcm_locked  (locked)
    );

    integer cyc = 0;
    always @(posedge rxc) cyc <= cyc + 1;

    initial begin
        $display("=== tb_rgmii_elab start ===");
        repeat (40) @(posedge rxc);
        rst = 1'b0;
        repeat (2000) @(posedge rxc);        // ~16 us, MMCM 与 IDELAYCTRL 都有充裕时间
        $display("ELAB_STATE locked=%b idelay_rdy=%b gmii_clk_toggling=%b rxc_cycles=%0d",
                 locked, idly_rdy, (gclk === 1'bx) ? 1'b0 : 1'b1, cyc);
        if (locked !== 1'b1)
            $display("ELAB_FAIL mmcm_locked not asserted (检查 CLKIN1_PERIOD/分频比)");
        else if (idly_rdy !== 1'b1)
            $display("ELAB_FAIL idelay_rdy not asserted (检查 REFCLK_FREQUENCY/参考时钟)");
        else
            $display("ELAB_PASS");
        $finish;
    end

endmodule
