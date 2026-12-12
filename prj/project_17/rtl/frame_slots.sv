`timescale 1ns/1ps
// Ordered frame storage across unrelated clocks. A rejected frame never publishes
// a descriptor. A slot remains owned by the reader until its final consumption.
module frame_slots #(
    parameter integer SLOT_LOG2 = 4,
    parameter integer META_WIDTH = 25,
    parameter integer UI_BANKED = 0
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
    reg [SLOT_LOG2:0] written = 0, consumed = 0;
    wire [SLOT_LOG2:0] consumed_w;
    reg [7:0] windex = 0;
    reg dropping = 0;
    wire empty, full, wr_busy, rd_busy, wr_async;
    reg wreset=1;
    always @(posedge wclk) wreset <= wr_async;
    wire push = wvalid && wlast && waccept && wready;

    assign wused = written - consumed_w;
    assign wready = !wr_busy && !full && wused != SLOTS && !dropping && !wreset;
    assign rvalid = !empty && !rd_busy;

    xpm_cdc_async_rst #(.DEST_SYNC_FF(4)) sync_write_reset
        (.src_arst(reset), .dest_clk(wclk), .dest_arst(wr_async));
    xpm_cdc_gray #(.WIDTH(SLOT_LOG2+1), .DEST_SYNC_FF(3),
        .REG_OUTPUT(1), .INIT_SYNC_FF(1)) return_count (
        .src_clk(rclk), .src_in_bin(consumed),
        .dest_clk(wclk), .dest_out_bin(consumed_w)
    );

    xpm_fifo_async #(.FIFO_WRITE_DEPTH(SLOTS*2), .WRITE_DATA_WIDTH(META_WIDTH),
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
    end

    wire write_word = wvalid && wready;
    generate if (UI_BANKED) begin : banks
        // 128 slots: eight independent 16-slot groups. An address stage,
        // BRAM read and output FF, then 4:1 and 2:1 registered selects.
        // consumed is stable from W_FETCH through the final AXI B response.
        wire [63:0] word [0:7];
        reg [63:0] lo, hi;
        for (genvar i=0;i<8;i=i+1) begin : bank
            (* ram_style="block", cascade_height=1 *) reg [63:0] mem [0:4095];
            (* keep="true" *) reg [11:0] read_addr;
            reg [63:0] q, pipe;
            always @(posedge wclk)
                if (write_word && written[6:4]==i) mem[{written[3:0],windex}] <= wdata;
            always @(posedge rclk) begin
                if (ren) read_addr <= {consumed[3:0],rindex};
                q <= mem[read_addr];
                pipe <= q;
            end
            assign word[i]=pipe;
        end
        always @(posedge rclk) begin
            lo <= word[{1'b0,consumed[5:4]}];
            hi <= word[{1'b1,consumed[5:4]}];
            rdata <= consumed[6] ? hi : lo;
        end
    end else begin : single
        (* ram_style="block" *) reg [63:0] data [0:SLOTS*256-1];
        always @(posedge wclk)
            if (write_word) data[{written[SLOT_LOG2-1:0],windex}] <= wdata;
        always @(posedge rclk)
            if (ren) rdata <= data[{consumed[SLOT_LOG2-1:0],rindex}];
    end endgenerate
endmodule
