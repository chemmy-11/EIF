// Independent complete-frame queue for each reverse hop.
`timescale 1ns/1ps
module return_path (
    input wire reset, wclk, rclk, rreset,
    input wire [63:0] word_data, input wire word_valid, word_last, accept,
    input wire [10:0] length,
    output wire overflow, output reg [31:0] sent,
    output wire [63:0] data, output wire [7:0] keep,
    output wire valid, last, input wire ready
);
    reg active;
    reg [7:0] pos;
    wire [63:0] raw;
    wire [10:0] size;
    wire [10:0] last_byte=size-1'b1;
    wire [2:0] shift=3'd0-size[2:0];
    wire available;
    wire load=!active && available;
    wire advance=active && ready;
    assign valid=active;
    assign last=pos==last_byte[10:3];
    assign keep=last ? 8'hff << shift : 8'hff;
    assign data=last ? raw << (shift*8) : raw;
    frame_slots #(.SLOT_LOG2(7),.META_WIDTH(11)) frames(
        .reset(reset),.clear_overflow(1'b0),.wclk(wclk),.rclk(rclk),.wdata(word_data),
        .wvalid(word_valid),.wlast(word_last),.waccept(accept),.wmeta(length),
        .wready(),.wused(),.overflow(overflow),.rvalid(available),.rmeta(size),
        .rindex(load ? 8'd0 : pos+1'b1),.ren(load || (advance && !last)),
        .release_slot(advance && last),.rdata(raw));
    always @(posedge rclk) begin
        if (rreset) begin
            active<=0;
            pos<=0;
            sent<=0;
        end else if (load) begin
            active<=1;
            pos<=0;
        end else if (advance) begin
            pos<=pos+1'b1;
            if (last) begin
                active<=0;
                sent<=sent+1'b1;
            end
        end
    end
endmodule
