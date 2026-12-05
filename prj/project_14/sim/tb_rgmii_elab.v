`timescale 1ns/1ps
// Elaboration + primitive-configuration bench for rgmii_if.
// Check primitive elaboration and the default calibration startup sequence.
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
    reg cfg_clk = 0;
    always #5 cfg_clk = ~cfg_clk;
    wire [31:0] cfg_status;
    wire [44:0] initial_taps;
    reg  [7:0] gtxd   = 8'd0;
    reg        gtxen  = 1'b0;
    reg        gtxer  = 1'b0;

    rgmii_if u_dut (
        .clk_ref300   (ref300),
        .ref_locked   (!rst),
        .rst          (rst),
        .rst_mac      (rst),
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
        .rx_rise (), .rx_fall (),
        .cfg_clk (cfg_clk), .cfg_command (3'd0), .cfg_taps (45'd0),
        .cfg_status (cfg_status), .tap_before (), .tap_after (), .tap_default (initial_taps)
    );

    integer cyc = 0;
    always @(posedge rxc) cyc <= cyc + 1;

    initial begin
        $display("=== tb_rgmii_elab start ===");
        repeat (40) @(posedge rxc);
        rst = 1'b0;
        wait (cfg_status[7:4] == 4'b1101);
        if (^initial_taps === 1'bx) $fatal(1, "Default tap readback is unknown");
        $display("ELAB_PASS status=%08h taps=%h cycles=%0d", cfg_status, initial_taps, cyc);
        $finish;
    end

    initial begin
        #200000;
        $fatal(1, "RGMII startup timeout status=%08h", cfg_status);
    end
endmodule
