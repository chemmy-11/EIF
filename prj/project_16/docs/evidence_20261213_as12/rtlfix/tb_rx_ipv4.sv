// rx_ipv4 D5 testbench: T1 clean, T2 stray-beat contamination, T3 self-heal,
// T4 back-to-back frames with NO idle cycle (full-rate streaming).
// Compile without -d FIXED for the original module, with -d FIXED for the fix.
`timescale 1ns/1ps
module tb_rx_ipv4;
`ifdef FIXED
    localparam integer T2_EXPECT = 1;
`else
    localparam integer T2_EXPECT = 0;
`endif
    reg clk = 0, reset = 1, link_up = 1;
    reg [63:0] data = 0;
    reg [7:0] keep = 0;
    reg valid = 0, last = 0;
    wire [63:0] wdata;
    wire wvalid, wlast, accept;
    wire [59:0] meta;
    wire [31:0] rejected;

    rx_ipv4 #(.TARGET(0)) dut (
        .clk(clk), .reset(reset), .enable(1'b1), .link_up(link_up),
        .data(data), .keep(keep), .valid(valid), .last(last),
        .word_data(wdata), .word_valid(wvalid), .word_last(wlast),
        .accept(accept), .metadata(meta), .rejected(rejected)
    );

    always #3.2 clk = ~clk;

    integer errors = 0, accepts = 0;
    always @(posedge clk) if (accept) accepts = accepts + 1;

    reg [7:0] frame [0:251];
    integer i;
    initial begin
        for (i = 0; i < 252; i = i + 1) frame[i] = i[7:0];
        frame[0] = 8'h45; frame[1] = 8'h00;
        frame[2] = 8'h00; frame[3] = 8'hFC;   // IPv4 total = 252
        frame[6] = 8'h00; frame[7] = 8'h00;
    end

    function [63:0] word_of(input integer base);
        integer k;
        begin
            word_of = 64'd0;
            for (k = 0; k < 8; k = k + 1)
                if (base + k < 252) word_of[8*k +: 8] = frame[base + k];
        end
    endfunction

    task beat(input [63:0] d, input [7:0] k, input l);
        begin
            @(negedge clk);
            data = d; keep = k; valid = 1'b1; last = l;
        end
    endtask

    task gap;
        begin
            @(negedge clk);
            valid = 1'b0; last = 1'b0; data = 0; keep = 0;
            repeat (2) @(negedge clk);
        end
    endtask

    // 31 full beats + 4-byte tail in MS lanes; leaves tvalid high
    task frame_nogap;
        integer b;
        begin
            for (b = 0; b < 31; b = b + 1) beat(word_of(b*8), 8'hFF, 1'b0);
            beat(word_of(31*8), 8'hF0, 1'b1);
        end
    endtask

    task send_frame;
        begin
            frame_nogap;
            gap;
        end
    endtask

    integer base_accepts;
    initial begin
        repeat (4) @(negedge clk);
        reset = 0;
        repeat (4) @(negedge clk);

        // T1: clean frame must be accepted
        base_accepts = accepts;
        send_frame;
        repeat (4) @(negedge clk);
        if ((accepts - base_accepts) != 1) begin
            $display("T1 FAIL clean frame: accepts+%0d (want 1)", accepts - base_accepts);
            errors = errors + 1;
        end else $display("T1 PASS clean frame accepted");

        // T2: one stray valid beat (keep=0xF0, no tlast), then a clean frame
        beat(64'hDEADBEEF_DEADBEEF, 8'hF0, 1'b0);
        gap;
        base_accepts = accepts;
        send_frame;
        repeat (4) @(negedge clk);
        if ((accepts - base_accepts) != T2_EXPECT) begin
            $display("T2 FAIL stray-beat case: accepts+%0d (want %0d)", accepts - base_accepts, T2_EXPECT);
            errors = errors + 1;
        end else $display("T2 PASS stray-beat case: accepts+%0d (want %0d)", accepts - base_accepts, T2_EXPECT);

        // T3: self-heal after the previous tlast
        base_accepts = accepts;
        send_frame;
        repeat (4) @(negedge clk);
        if ((accepts - base_accepts) != 1) begin
            $display("T3 FAIL no self-heal: accepts+%0d", accepts - base_accepts);
            errors = errors + 1;
        end else $display("T3 PASS self-heal accepted");

        // T4: two frames back-to-back, no idle cycle (full-rate streaming)
        gap;
        base_accepts = accepts;
        frame_nogap;      // frame A, ends on tlast
        frame_nogap;      // frame B starts on the very next beat, tvalid never drops
        gap;
        repeat (4) @(negedge clk);
        if ((accepts - base_accepts) != 2) begin
            $display("T4 FAIL back-to-back: accepts+%0d (want 2)", accepts - base_accepts);
            errors = errors + 1;
        end else $display("T4 PASS back-to-back frames accepted");

        $display("TB_RX_IPV4 errors=%0d rejected=%0d accepts=%0d", errors, rejected, accepts);
        if (errors == 0) $display("TB_RX_IPV4: PASS");
        else $display("TB_RX_IPV4: FAIL");
        $finish;
    end
endmodule
