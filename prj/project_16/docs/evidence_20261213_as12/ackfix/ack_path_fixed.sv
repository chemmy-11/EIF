`timescale 1ns/1ps
// Reverse ACKs have their own buffer and MAC egress. No G1 state reaches it.
// FIX v1: frame-start (SOP) resynchronisation, same defect family as prj17 rx_ipv4 (D5).
// beat/good only reset on tx_reset or rx_last, so any valid beat outside a framed
// burst desynchronises the parser and the following frame is rejected.
// SOP = first valid beat after a gap, or the beat right after an rx_last.
// Both the per-beat `beat_ok` case AND `valid_ack` use the effective values.
module ack_path (
    input wire reset, tx_reset, mac_reset, tx_clk, mac_clk, link_up,
    input wire [63:0] rx_data,
    input wire [7:0] rx_keep,
    input wire rx_valid, rx_last,
    output wire [7:0] mac_data,
    output wire mac_valid, mac_last,
    input wire mac_ready,
    output reg [31:0] accepted,
    output reg [31:0] rejected,
    output wire overflow
);
    reg [7:0] beat;
    reg good, in_frame, prev_last;
    wire [3:0] bytes =
        rx_keep==8'hff ? 8 : rx_keep==8'hfe ? 7 : rx_keep==8'hfc ? 6 :
        rx_keep==8'hf8 ? 5 : rx_keep==8'hf0 ? 4 : rx_keep==8'he0 ? 3 :
        rx_keep==8'hc0 ? 2 : rx_keep==8'h80 ? 1 : 0;
    wire [63:0] normalized = rx_data >> ((4'd8 - bytes)*8);
    wire sop = rx_valid && (!in_frame || prev_last);
    wire [7:0] beat_eff = sop ? 8'd0 : beat;
    wire good_eff = sop ? 1'b1 : good;
    wire valid_ack = good_eff && beat_eff == 9 && bytes == 8 && link_up;
    reg beat_ok;
    always @* begin
        beat_ok = rx_keep == 8'hff;
        case (beat_eff)
            0: beat_ok = beat_ok && rx_data[7:0] == 8'h45 &&
                rx_data[31:16] == 16'h5000 && (rx_data[55:48] & 8'hbf) == 0 &&
                rx_data[63:56] == 0;
            1: beat_ok = beat_ok && rx_data[15:8] == 17 &&
                rx_data[63:32] == 32'h02000a0a;
            2: beat_ok = beat_ok && rx_data[31:0] == 32'h01000a0a &&
                rx_data[63:32] == 32'h99b799b7;
            3: beat_ok = beat_ok && rx_data[15:0] == 16'h3c00 &&
                rx_data[63:32] == 32'h32505047;
            4: beat_ok = beat_ok && rx_data[31:0] == 32'h00020301;
            default: ;
        endcase
    end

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
        .reset(reset), .clear_overflow(!link_up), .wclk(tx_clk), .rclk(mac_clk), .wdata(normalized),
        .wvalid(rx_valid), .wlast(rx_last), .waccept(valid_ack), .wmeta(11'd80),
        .wready(slot_ready), .wused(), .overflow(overflow),
        .rvalid(available), .rmeta(length), .rindex(load ? 8'd0 : pos[10:3] + 1'b1),
        .ren(load || advance), .release_slot(consume && last), .rdata(word_data)
    );

    always @(posedge tx_clk) begin
        if (tx_reset) begin
            good <= 1;
            beat <= 0;
            in_frame <= 0;
            prev_last <= 0;
            accepted <= 0;
            rejected <= 0;
        end else if (!rx_valid) begin
            in_frame <= 0;
            prev_last <= 0;
        end else begin
            in_frame <= 1;
            prev_last <= rx_last;
            if (sop) begin
                beat <= 0;
                good <= 1;
            end
            if (rx_last) begin
                if (valid_ack && slot_ready) accepted <= accepted + 1'b1;
                else rejected <= rejected + 1'b1;
                good <= 1;
                beat <= 0;
            end else begin
                good <= good_eff && beat_ok && link_up;
                if (!(&beat_eff)) beat <= beat_eff + 1'b1;
            end
        end
    end

    relay3_rewrap #(.SRC_MAC(48'h020000000a01), .DST_MAC(48'h083c03a02696)) wrap (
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
