`timescale 1ns/1ps
// Ordered frame storage across unrelated clocks. A rejected frame never publishes
// a descriptor. A slot remains owned by the reader until its final consumption.
module frame_slots #(
    parameter integer SLOT_LOG2 = 4,
    parameter integer META_WIDTH = 25
) (
    input  wire reset, clear_overflow,
    input  wire wclk, rclk,
    input  wire [63:0] wdata,
    input  wire wvalid, wlast, waccept,
    input  wire [META_WIDTH-1:0] wmeta,
    output wire wready,
    output wire [SLOT_LOG2:0] wused,
    output reg  overflow = 0,
    output wire rvalid,
    output wire [META_WIDTH-1:0] rmeta,
    input  wire [7:0] rindex,
    input  wire ren, release_slot,
    output reg  [63:0] rdata
);
    localparam integer SLOTS = 1 << SLOT_LOG2;
    (* ram_style="block" *) reg [63:0] data [0:SLOTS*256-1];
    reg [SLOT_LOG2:0] written = 0, consumed = 0;
    wire [SLOT_LOG2:0] consumed_w;
    reg [7:0] windex = 0;
    reg dropping = 0;
    wire empty, full, wr_busy, rd_busy, wreset;
    wire push = wvalid && wlast && waccept && wready;

    assign wused = written - consumed_w;
    assign wready = !wr_busy && !full && wused != SLOTS && !dropping && !wreset;
    assign rvalid = !empty && !rd_busy;

    xpm_cdc_async_rst #(.DEST_SYNC_FF(4)) sync_write_reset
        (.src_arst(reset), .dest_clk(wclk), .dest_arst(wreset));
    xpm_cdc_gray #(.WIDTH(SLOT_LOG2+1), .DEST_SYNC_FF(3),
        .REG_OUTPUT(1), .INIT_SYNC_FF(1)) return_count (
        .src_clk(rclk), .src_in_bin(consumed),
        .dest_clk(wclk), .dest_out_bin(consumed_w)
    );

    xpm_fifo_async #(.FIFO_WRITE_DEPTH(SLOTS), .WRITE_DATA_WIDTH(META_WIDTH),
        .READ_DATA_WIDTH(META_WIDTH), .READ_MODE("fwft"), .FIFO_READ_LATENCY(0),
        .CDC_SYNC_STAGES(3), .USE_ADV_FEATURES("0000"), .DOUT_RESET_VALUE("0"))
    descriptors (
        .rst(wreset), .wr_clk(wclk), .rd_clk(rclk), .din(wmeta), .wr_en(push),
        .rd_en(release_slot && rvalid), .dout(rmeta), .empty(empty), .full(full),
        .wr_rst_busy(wr_busy), .rd_rst_busy(rd_busy),
        .sleep(1'b0), .injectsbiterr(1'b0), .injectdbiterr(1'b0)
    );

    always @(posedge wclk) begin
        if (wreset || wr_busy) begin
            written <= 0;
            windex <= 0;
            dropping <= 0;
            overflow <= 0;
        end else begin
            if (clear_overflow) overflow <= 0;
            if (wvalid) begin
                if (wready)
                    data[{written[SLOT_LOG2-1:0],windex}] <= wdata;
                if (!wready || (!wlast && &windex)) dropping <= 1;
                if (wlast) begin
                    if (push) written <= written + 1'b1;
                    if (!wready && waccept) overflow <= 1;
                    dropping <= 0;
                    windex <= 0;
                end else begin
                    windex <= windex + 1'b1;
                end
            end
        end
    end

    always @(posedge rclk) begin
        if (rd_busy) consumed <= 0;
        else if (release_slot && rvalid) consumed <= consumed + 1'b1;
        if (ren) rdata <= data[{consumed[SLOT_LOG2-1:0],rindex}];
    end
endmodule
