// SFPC has no path to the relay write engine. Complete frames only, 128 x 2 KiB.
`timescale 1ns/1ps
module outlet (
    input wire reset, tx_reset, mac_reset, tx_clk, mac_clk, link_up,
    input wire [63:0] rx_data, input wire [7:0] rx_keep, input wire rx_valid, rx_last,
    output wire [7:0] mac_data, output wire mac_valid, mac_last, input wire mac_ready,
    output reg [31:0] accepted, sent, output wire [31:0] rejected,
    output wire [7:0] used, output reg [7:0] peak, output wire overflow
);
    wire [63:0] normalized;
    wire [59:0] metadata;
    wire wvalid,wlast,publish;
    rx_ipv4 receive (.clk(tx_clk),.reset(tx_reset),.enable(1'b1),.link_up(link_up),
        .data(rx_data),.keep(rx_keep),.last(rx_last),.valid(rx_valid),.word_data(normalized),
        .word_valid(wvalid),.word_last(wlast),.accept(publish),.metadata(metadata),.rejected(rejected));
    wire slot_ready, available;
    wire [10:0] length;
    reg active;
    reg [10:0] pos;
    wire [63:0] word_data;
    wire [7:0] byte_data = word_data[pos[2:0]*8 +:8];
    wire last = pos + 1'b1 == length;
    wire consume;
    wire load = !active && available;
    wire advance = consume && !last && pos[2:0] == 7;
    frame_slots #(.SLOT_LOG2(7), .META_WIDTH(11)) slots (
        .reset(reset), .clear_overflow(1'b0), .wclk(tx_clk), .rclk(mac_clk), .wdata(normalized),
        .wvalid(wvalid), .wlast(wlast), .waccept(publish), .wmeta(metadata[10:0]),
        .wready(slot_ready), .wused(used), .overflow(overflow),
        .rvalid(available), .rmeta(length), .rindex(load ? 8'd0 : pos[10:3] + 1'b1),
        .ren(load || advance), .release_slot(consume && last), .rdata(word_data)
    );

    always @(posedge tx_clk) begin
        if (tx_reset) begin
            accepted <= 0;
            peak <= 0;
        end else begin
            if (used>peak) peak<=used;
            if (publish && slot_ready) accepted<=accepted+1'b1;
        end
    end
    always @(posedge mac_clk) begin
        if (mac_reset) sent<=0;
        else if (mac_valid && mac_ready && mac_last) sent<=sent+1'b1;
    end
    relay3_rewrap #(.SRC_MAC(48'h020000000b01), .DST_MAC(48'ha82bdd76dfa2)) wrap (
        .clk(mac_clk), .rst_n(!mac_reset), .s_valid(active), .s_ready(consume),
        .s_data(byte_data), .s_sop(pos==0), .s_eop(last), .m_valid(mac_valid),
        .m_data(mac_data), .m_sop(), .m_eop(mac_last), .m_ready(mac_ready)
    );

    always @(posedge mac_clk) begin
        if (mac_reset) begin
            active <= 0;
            pos <= 0;
        end else if (load) begin
            active <= 1;
            pos <= 0;
        end else if (active && consume) begin
            pos <= pos + 1'b1;
            if (last) active <= 0;
        end
    end
endmodule
