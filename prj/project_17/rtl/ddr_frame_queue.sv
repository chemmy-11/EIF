`timescale 1ns/1ps
// MIG UI clock. One AXI burst per frame; independent write and read engines.
module ddr_frame_queue (
    input wire clk, reset, calibrated, flush,
    input wire armed,
    input wire [31:0] transfer_id, input wire [15:0] epoch,
    input wire [7:0] expected_frames,
    input wire [31:0] expected_bytes,
    input wire read_enable,
    input wire ingress_valid,
    input wire [59:0] ingress_meta,
    output wire ingress_read,
    output wire [7:0] ingress_index,
    input wire [63:0] ingress_data,
    output wire ingress_release,
    output wire idle,
    output reg [7:0] occupancy, peak,
    output reg [31:0] committed, retired, rejected,
    output reg fault, output reg complete,
    output reg [511:0] stage_data,
    input wire tx_clk, stage_read,
    input wire [4:0] stage_index,
    output reg stage_full,
    output reg [11:0] stage_meta,
    input wire stage_done,
    output reg [31:0] awaddr,
    output wire [7:0] awlen,
    output wire awvalid,
    input wire awready,
    output wire [511:0] wdata,
    output wire wlast, wvalid,
    input wire wready,
    input wire [1:0] bresp,
    input wire bvalid,
    output wire bready,
    output reg [31:0] araddr,
    output wire [7:0] arlen,
    output wire arvalid,
    input wire arready,
    input wire [511:0] rdata,
    input wire [1:0] rresp,
    input wire rlast, rvalid,
    output wire rready
);
    localparam [3:0] W_IDLE=0, W_AW=1, W_FETCH=2, W_STORE=3, W_SEND=4, W_RESP=5,
                     W_CHECK=6, W_PIPE=7, W_CAPTURE=8, W_AUTH=9, W_DROP=10;
    localparam [2:0] R_IDLE=0, R_AR=1, R_DATA=2, R_FULL=3, R_RETURN=4, R_LOOKUP=5, R_PUBLISH=6;
    reg [3:0] ws;
    reg [2:0] rs;
    reg [6:0] head, tail;
    (* ram_style="distributed" *) reg [66:0] descriptors [0:127];
    (* ram_style="block" *) reg [511:0] stage [0:31];
    reg [11:0] write_meta;
    reg [4:0] write_last, write_beat, read_last, read_beat;
    reg [2:0] lane;
    reg [511:0] product;
    reg [63:0] prefetched_word;
    reg [32:0] next_bytes;
    reg [127:0] seen;
    reg seen_meta, read_error;
    reg [31:0] data_bytes;
    reg [7:0] data_frames;
    reg [2:0] pipe_count;
    reg [59:0] held_meta;
    reg approved, pad_word;
    wire [10:0] length = held_meta[10:0];
    wire [10:0] length_minus_one = length - 1'b1;
    wire is_meta = held_meta[11];
    wire [6:0] fragment = held_meta[18:12];
    wire matching_transfer = held_meta[59:28] == transfer_id &&
                   held_meta[27:20] == expected_frames;
    wire authorized = armed && matching_transfer && (is_meta ? !seen_meta :
                             !seen[fragment] && next_bytes <= {1'b0,expected_bytes});
    wire reject_frame = ws == W_DROP;
    wire commit = bready && bvalid && bresp == 0;
    wire retire = rs == R_FULL && stage_done;
    // Slot is the ring index. The generation increments once per accepted ARM.
    reg [66:0] descriptor;
    always @(posedge clk) descriptor <= descriptors[head];
    wire [11:0] front = descriptor[11:0];
    wire owned = descriptor[66:19] == {epoch,transfer_id};
    wire [10:0] front_last_byte = front[10:0] - 1'b1;

    assign idle = (ws == W_IDLE && rs == R_IDLE);
    assign ingress_read = ws == W_FETCH;
    assign ingress_index = {write_beat,lane};
    assign ingress_release = reject_frame || (bready && bvalid);
    assign awlen = {3'd0,write_last};
    assign awvalid = ws == W_AW;
    assign wdata = product;
    assign wlast = write_beat == write_last;
    assign wvalid = ws == W_SEND;
    assign bready = ws == W_RESP;
    assign arlen = {3'd0,read_last};
    assign arvalid = rs == R_AR;
    assign rready = rs == R_DATA;

    // Decouple the MIG read bus from the dual-clock staging RAM. R_PUBLISH
    // is the last write cycle, before the synchronized reader sees stage_full.
    reg [511:0] stage_input;
    reg [4:0] stage_addr;
    reg stage_we=0;
    always @(posedge clk) begin
        stage_input <= rdata;
        stage_addr <= read_beat;
        stage_we <= rvalid && rready;
        if (stage_we) stage[stage_addr] <= stage_input;
    end
    always @(posedge tx_clk)
        if (stage_read) stage_data <= stage[stage_index];
    always @(posedge clk)
        prefetched_word <= ingress_data;

    always @(posedge clk) begin
        if (reset || (flush && idle)) begin
            ws <= W_IDLE;
            rs <= R_IDLE;
            head <= 0;
            tail <= 0;
            occupancy <= 0;
            peak <= 0;
            committed <= 0;
            retired <= 0;
            rejected <= 0;
            stage_full <= 0;
            fault <= 0;
            seen <= 0;
            seen_meta <= 0;
            complete <= 0;
            data_frames <= 0;
            data_bytes <= 0;
        end else begin
            case ({commit,retire})
                2'b10: begin
                    occupancy <= occupancy + 1'b1;
                    if (occupancy >= peak) peak <= occupancy + 1'b1;
                end
                2'b01: occupancy <= occupancy - 1'b1;
                default: ;
            endcase
            if (reject_frame) rejected <= rejected + 1'b1;
            case (ws)
                W_IDLE: if (calibrated && ingress_valid && !flush && !fault) begin
                    held_meta <= ingress_meta;
                    ws <= W_CAPTURE;
                end
                W_CAPTURE: begin
                    next_bytes <= {1'b0,data_bytes} + {22'd0,length};
                    ws <= W_CHECK;
                end
                W_CHECK: begin
                    approved <= authorized && occupancy < 128;
                    ws <= W_AUTH;
                end
                W_AUTH: if (approved && !flush) begin
                    awaddr <= {14'd0,tail,11'd0};
                    write_last <= length_minus_one[10:6];
                    write_meta <= held_meta[11:0];
                    write_beat <= 0;
                    lane <= 0;
                    ws <= W_AW;
                end else ws <= W_DROP;
                W_DROP: ws <= W_IDLE;
                W_AW: if (awready) ws <= W_FETCH;
                W_FETCH: begin
                    pipe_count <= 0;
                    pad_word <= {write_beat,lane} > length_minus_one[10:3];
                    ws <= W_PIPE;
                end
                W_PIPE: begin
                    pipe_count <= pipe_count + 1'b1;
                    if (pipe_count == 4) ws <= W_STORE;
                end
                W_STORE: begin
                    // Padding inside a slot is invisible on the wire and written
                    // as zero when the 64-byte beat extends past the frame.
                    product <= {(pad_word ? 64'd0 : prefetched_word),product[511:64]};
                    lane <= lane + 1'b1;
                    ws <= (&lane) ? W_SEND : W_FETCH;
                end
                W_SEND: if (wready) begin
                    write_beat <= write_beat + 1'b1;
                    ws <= wlast ? W_RESP : W_FETCH;
                end
                W_RESP: if (bvalid) begin
                    if (bresp == 0) begin
                        descriptors[tail] <= {epoch,transfer_id,fragment,write_meta};
                        tail <= tail + 1'b1;
                        committed <= committed + 1'b1;
                        if (write_meta[11]) seen_meta <= 1;
                        else begin
                            seen[fragment] <= 1;
                            data_bytes <= next_bytes[31:0];
                            data_frames <= data_frames + 1'b1;
                            if (data_frames+1'b1 == expected_frames) begin
                                if (next_bytes == {1'b0,expected_bytes}) complete <= 1;
                                else fault <= 1;
                            end
                        end
                    end else fault <= 1;
                    ws <= W_IDLE;
                end
                default: ws <= W_IDLE;
            endcase
            case (rs)
                R_IDLE: if (calibrated && read_enable && !flush && !fault &&
                            !stage_done && occupancy != 0) begin
                    rs <= R_LOOKUP;
                end
                R_LOOKUP: begin
                    araddr <= {14'd0,head,11'd0};
                    stage_meta <= front;
                    read_last <= front_last_byte[10:6];
                    read_beat <= 0;
                    read_error <= 0;
                    if (!owned) fault <= 1;
                    else rs <= R_AR;
                end
                R_AR: if (arready) rs <= R_DATA;
                R_DATA: if (rvalid) begin
                    read_beat <= read_beat + 1'b1;
                    if (rresp != 0 || (rlast != (read_beat == read_last))) read_error <= 1;
                    if (rlast) begin
                        if (read_error || rresp != 0 || read_beat != read_last) begin
                            fault <= 1;
                            rs <= R_IDLE;
                        end else begin
                            rs <= R_PUBLISH;
                        end
                    end
                end
                R_PUBLISH: begin
                    stage_full <= 1;
                    rs <= R_FULL;
                end
                R_FULL: if (stage_done) begin
                    stage_full <= 0;
                    head <= head + 1'b1;
                    retired <= retired + 1'b1;
                    rs <= R_RETURN;
                end
                R_RETURN: if (!stage_done) rs <= R_IDLE;
                default: rs <= R_IDLE;
            endcase
        end
    end
endmodule
