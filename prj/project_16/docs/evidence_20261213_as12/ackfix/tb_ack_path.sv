// ack_path D5-family testbench.
// T1 clean 80 B ACK frame; T2 stray valid beat then clean frame; T3 self-heal;
// T4 two frames back-to-back with no idle cycle; N1 last-beat keep != 0xFF;
// N2 only 9 beats (72 B).
// Compile with -d FIXED for ack_path_fixed.sv (T2 expectation flips to accept).
`timescale 1ns/1ps
module tb_ack_path;
`ifdef FIXED
    localparam integer T2_ACCEPT = 1;
`else
    localparam integer T2_ACCEPT = 0;
`endif
    reg tx_clk = 0, mac_clk = 0;
    reg reset = 1, tx_reset = 1, mac_reset = 1, link_up = 1;
    reg [63:0] rx_data = 0;
    reg [7:0] rx_keep = 0;
    reg rx_valid = 0, rx_last = 0;
    wire [7:0] mac_data;
    wire mac_valid, mac_last;
    wire [31:0] accepted, rejected;
    wire overflow;

    ack_path dut (
        .reset(reset), .tx_reset(tx_reset), .mac_reset(mac_reset),
        .tx_clk(tx_clk), .mac_clk(mac_clk), .link_up(link_up),
        .rx_data(rx_data), .rx_keep(rx_keep), .rx_valid(rx_valid), .rx_last(rx_last),
        .mac_data(mac_data), .mac_valid(mac_valid), .mac_last(mac_last), .mac_ready(1'b1),
        .accepted(accepted), .rejected(rejected), .overflow(overflow)
    );

    always #3.2 tx_clk = ~tx_clk;
    initial begin #1.3; forever #3.2 mac_clk = ~mac_clk; end

    integer errors = 0;
    reg [7:0] frame [0:79];
    integer i;
    initial begin
        for (i = 0; i < 80; i = i + 1) frame[i] = 8'h00;
        frame[0] = 8'h45; frame[1] = 8'h00;
        frame[2] = 8'h00; frame[3] = 8'h50;      // IPv4 total length = 80
        frame[4] = 8'h00; frame[5] = 8'h00;
        frame[6] = 8'h00; frame[7] = 8'h00;
        frame[8] = 8'h40; frame[9] = 8'd17;      // TTL, UDP
        frame[10] = 8'h00; frame[11] = 8'h00;    // checksum (not checked by ack_path)
        frame[12] = 8'h0A; frame[13] = 8'h0A; frame[14] = 8'h00; frame[15] = 8'h02; // src 10.10.0.2
        frame[16] = 8'h0A; frame[17] = 8'h0A; frame[18] = 8'h00; frame[19] = 8'h01; // dst 10.10.0.1
        frame[20] = 8'hB7; frame[21] = 8'h99;    // 47001
        frame[22] = 8'hB7; frame[23] = 8'h99;    // 47001
        frame[24] = 8'h00; frame[25] = 8'h3C;    // UDP length 60
        frame[26] = 8'h00; frame[27] = 8'h00;
        frame[28] = 8'h47; frame[29] = 8'h50; frame[30] = 8'h50; frame[31] = 8'h32; // "GPP2"
        frame[32] = 8'h01; frame[33] = 8'h03; frame[34] = 8'h02; frame[35] = 8'h00; // ver/kind/dir/flags
    end

    function [63:0] word_of(input integer base);
        integer k;
        begin
            word_of = 64'd0;
            for (k = 0; k < 8; k = k + 1) word_of[8*k +: 8] = frame[base + k];
        end
    endfunction

    task beat(input [63:0] d, input [7:0] k, input l);
        begin
            @(negedge tx_clk);
            rx_data = d; rx_keep = k; rx_valid = 1'b1; rx_last = l;
        end
    endtask

    // xpm_fifo_async asserts wr_rst_busy after reset; no frame can publish until it clears.
    task wait_ready;
        begin
            while (!dut.slot_ready) @(negedge tx_clk);
            repeat (2) @(negedge tx_clk);
        end
    endtask

    task gap;
        begin
            @(negedge tx_clk);
            rx_valid = 1'b0; rx_last = 1'b0; rx_data = 0; rx_keep = 0;
            repeat (3) @(negedge tx_clk);
        end
    endtask

    task frame_tx(input integer nbeats, input [7:0] lkeep);
        integer b;
        begin
            for (b = 0; b < nbeats - 1; b = b + 1) beat(word_of(b*8), 8'hFF, 1'b0);
            beat(word_of((nbeats-1)*8), lkeep, 1'b1);
        end
    endtask

    integer base_acc, base_rej, d_acc, d_rej;
    task snapshot;
        begin
            base_acc = accepted; base_rej = rejected;
        end
    endtask
    task check(input [255:0] name, input integer want_acc, input integer want_rej);
        begin
            d_acc = accepted - base_acc;
            d_rej = rejected - base_rej;
            if (d_acc != want_acc || d_rej != want_rej) begin
                $display("%0s FAIL accepts+%0d(want %0d) rejects+%0d(want %0d)", name, d_acc, want_acc, d_rej, want_rej);
                errors = errors + 1;
            end else
                $display("%0s PASS accepts+%0d rejects+%0d", name, d_acc, d_rej);
        end
    endtask

    initial begin
        repeat (6) @(negedge tx_clk);
        reset = 0; tx_reset = 0; mac_reset = 0;
        repeat (6) @(negedge tx_clk);
        wait_ready;

        // T1: clean 80 B frame
        snapshot; wait_ready;
        frame_tx(10, 8'hFF); gap;
        check("T1 clean80B", 1, 0);

        // T2: one stray valid beat (no rx_last), then a clean frame
        beat(64'hDEADBEEF_DEADBEEF, 8'hF0, 1'b0);
        gap;
        snapshot; wait_ready;
        frame_tx(10, 8'hFF); gap;
        check("T2 stray-beat", T2_ACCEPT, 1 - T2_ACCEPT);

        // T3: self-heal after the previous rx_last
        snapshot; wait_ready;
        frame_tx(10, 8'hFF); gap;
        check("T3 self-heal", 1, 0);

        // T4: two frames back-to-back, no idle cycle
        gap; snapshot; wait_ready;
        frame_tx(10, 8'hFF);
        frame_tx(10, 8'hFF);
        gap;
        check("T4 back-to-back", 2, 0);

        // N1: last beat keep=0xF0 (half-word tail) must be rejected
        gap; snapshot; wait_ready;
        frame_tx(10, 8'hF0); gap;
        check("N1 half-tail", 0, 1);

        // N2: only 9 beats (72 B) must be rejected
        snapshot; wait_ready;
        frame_tx(9, 8'hFF); gap;
        check("N2 nine-beats", 0, 1);

        $display("TB_ACK_PATH errors=%0d accepted=%0d rejected=%0d overflow=%0d", errors, accepted, rejected, overflow);
        if (errors == 0) $display("TB_ACK_PATH: PASS");
        else $display("TB_ACK_PATH: FAIL");
        $finish;
    end
endmodule
