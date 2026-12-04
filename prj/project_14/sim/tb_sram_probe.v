// =============================================================================
// tb_sram_probe.v -- single-point read-latency probe for frame_slot_ram
// -----------------------------------------------------------------------------
// Purpose: settle "how many cycles after rd_en does rd_data become valid",
// and whether the readback is systematically off by one address.
// Method: drive EVERYTHING on the falling edge (3.2 ns before the sampling
//         rising edge, no race), and print post-NBA values with $strobe on
//         both edges so the trace shows exactly which edge updates rd_data.
// This is a measurement bench, not a pass/fail bench. No TEST_PASS marker.
// =============================================================================
`timescale 1ns/1ps
`include "prj14_pkg.vh"

module tb_sram_probe;

    reg clk = 1'b0;
    always #3.2 clk = ~clk;

    reg                    wr_en   = 1'b0;
    reg  [`P14_SLOT_IDX_W-1:0] wr_slot = 0;
    reg  [7:0]             wr_addr = 0;
    reg  [63:0]            wr_data = 0;
    reg                    rd_en   = 1'b0;
    reg  [`P14_SLOT_IDX_W-1:0] rd_slot = 0;
    reg  [7:0]             rd_addr = 0;
    wire [63:0]            rd_data;

    frame_slot_ram dut (
        .clk_wr  (clk),
        .clk_rd  (clk),
        .wr_en   (wr_en),
        .wr_slot (wr_slot),
        .wr_addr (wr_addr),
        .wr_data (wr_data),
        .rd_en   (rd_en),
        .rd_slot (rd_slot),
        .rd_addr (rd_addr),
        .rd_data (rd_data)
    );

    function [63:0] d64(input integer i);
        begin
            d64 = {8{i[7:0]}};
        end
    endfunction

    // post-NBA observation of both edges
    always @(posedge clk)
        $strobe("  POS t=%0t wr_en=%b wr=%0d:%0d wdat=%016X | rd_en=%b rd=%0d:%0d q=%016X",
                $time, wr_en, wr_slot, wr_addr, wr_data, rd_en, rd_slot, rd_addr, rd_data);
    always @(negedge clk)
        $strobe("  NEG t=%0t wr_en=%b wr=%0d:%0d wdat=%016X | rd_en=%b rd=%0d:%0d q=%016X",
                $time, wr_en, wr_slot, wr_addr, wr_data, rd_en, rd_slot, rd_addr, rd_data);

    integer i;

    initial begin
        $display("=== tb_sram_probe start ===");
        repeat (2) @(negedge clk);

        // ---- phase W: four known words into slot 0, addresses 0..3 ----
        $display("--- phase W: write slot0 addr0..3 ---");
        for (i = 0; i < 4; i = i + 1) begin
            @(negedge clk);
            wr_en   = 1'b1;
            wr_slot = 0;
            wr_addr = i[7:0];
            wr_data = d64(i + 1);   // addr0 -> 0x0101.., addr1 -> 0x0202.., etc.
            @(posedge clk);         // commit happens at this edge
        end
        @(negedge clk);
        wr_en = 1'b0;
        repeat (2) @(negedge clk);
        $display("--- phase W done, rd_data should still be X ---");

        // ---- phase R1: single-cycle rd_en on addr 1, watch the next 4 cycles ----
        $display("--- phase R1: rd_en high for exactly 1 rising edge, addr=1 ---");
        @(negedge clk);
        rd_slot = 0; rd_addr = 8'd1; rd_en = 1'b1;
        @(posedge clk);             // <-- sampling edge
        @(negedge clk);
        rd_en = 1'b0;               // drop immediately after the sampling edge
        $display("  R1 immediate-after-edge q=%016X  (expect 0202020202020202 after 1 cycle)", rd_data);
        repeat (3) @(negedge clk);
        $display("  R1 held-3-cycles  q=%016X  (must stay 0202020202020202)", rd_data);

        // ---- phase R2: same for addr 3, rd_en one edge, rd_addr stable ----
        $display("--- phase R2: rd_en high for exactly 1 rising edge, addr=3 ---");
        @(negedge clk);
        rd_slot = 0; rd_addr = 8'd3; rd_en = 1'b1;
        @(posedge clk);
        @(negedge clk);
        rd_en = 1'b0;
        $display("  R2 immediate-after-edge q=%016X  (expect 0404040404040404)", rd_data);
        repeat (3) @(negedge clk);
        $display("  R2 held-3-cycles  q=%016X", rd_data);

        // ---- phase R3: burst, rd_en high on 4 consecutive rising edges,
        //               address advancing 0,1,2,3 -> pipeline trace ----
        $display("--- phase R3: rd_en high 4 consecutive edges, addr 0,1,2,3 ---");
        for (i = 0; i < 4; i = i + 1) begin
            @(negedge clk);
            rd_en = 1'b1; rd_slot = 0; rd_addr = i[7:0];
            @(posedge clk);
        end
        @(negedge clk);
        rd_en = 1'b0;
        repeat (2) @(negedge clk);
        $display("--- phase R3 done ---");

        // ---- phase R4: rd_en low, must hold ----
        $display("--- phase R4: rd_en=0 for 3 edges, q must hold ---");
        repeat (3) @(negedge clk);

        $display("PROBE_DONE");
        $finish;
    end

    initial begin
        #100000;
        $display("PROBE_TIMEOUT at %0t", $time);
        $finish;
    end

endmodule
