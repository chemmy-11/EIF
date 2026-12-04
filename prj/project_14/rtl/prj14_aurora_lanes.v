`default_nettype none
module prj14_aurora_lanes (
    input wire [63:0] tx_data,
    input wire [7:0] tx_keep,
    output wire [0:63] ip_tx_data,
    output wire [0:7] ip_tx_keep,
    input wire [0:63] ip_rx_data,
    input wire [0:7] ip_rx_keep,
    output wire [63:0] rx_data,
    output wire [7:0] rx_keep
);
    // Record byte zero is at [7:0]. Aurora 12.0 Framing starts at
    // [0:7] with keep[0]; it counts the contiguous valid prefix on TLAST.
    genvar lane;
    generate
        for (lane = 0; lane < 8; lane = lane + 1) begin : g_lane
            assign ip_tx_data[lane*8 +: 8] = tx_data[lane*8 +: 8];
            assign ip_tx_keep[lane] = tx_keep[lane];
            assign rx_data[lane*8 +: 8] = ip_rx_data[lane*8 +: 8];
            assign rx_keep[lane] = ip_rx_keep[lane];
        end
    endgenerate
endmodule
`default_nettype wire
