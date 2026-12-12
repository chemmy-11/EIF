`timescale 1ns/1ps
// Fast behavioral memory for fault injection. This model is supplemental to MIG.
module aximodel (
    input wire clk, reset,
    input wire [31:0] awaddr, araddr,
    input wire [7:0] awlen, arlen,
    input wire awvalid, arvalid, wvalid, wlast, bready, rready,
    input wire [511:0] wdata,
    output wire awready, arready, wready,
    output reg bvalid, rvalid,
    output wire [1:0] bresp, rresp,
    output wire [511:0] rdata,
    output wire rlast,
    input wire wr_fault, rd_fault
);
    reg [511:0] data [0:4095];
    reg [11:0] write_word, read_word;
    reg [7:0] write_left, read_left;
    reg writing;
    assign awready = !writing && !bvalid;
    assign arready = !rvalid;
    assign wready = writing;
    assign rlast = read_left == 0;
    assign bresp = wr_fault ? 2 : 0;
    assign rresp = rd_fault ? 2 : 0;
    assign rdata = data[read_word];
    always @(posedge clk) begin
        if (reset) begin
            bvalid <= 0;
            rvalid <= 0;
            writing <= 0;
        end else begin
            if (awvalid && awready) begin
                write_word <= awaddr[17:6];
                write_left <= awlen;
                writing <= 1;
            end
            if (wvalid && wready) begin
                if (wlast != (write_left == 0)) $fatal(1,"AXI write count");
                data[write_word] <= wdata;
                write_word <= write_word + 1'b1;
                write_left <= write_left - 1'b1;
                if (wlast) begin
                    writing <= 0;
                    bvalid <= 1;
                end
            end
            if (bvalid && bready) bvalid <= 0;
            if (arvalid && arready) begin
                read_word <= araddr[17:6];
                read_left <= arlen;
                rvalid <= 1;
            end
            if (rvalid && rready) begin
                read_word <= read_word + 1'b1;
                read_left <= read_left - 1'b1;
                if (rlast) rvalid <= 0;
            end
        end
    end
endmodule
