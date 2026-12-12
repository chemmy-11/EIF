`timescale 1ns/1ps
// G2 applies commands and serializes only complete DDR reads. A launch owns
// the stream through the final handshake, including across window expiry.
module g2 #(
    parameter integer TICKS_PER_MS = 156250,
    parameter integer GUARD_TICKS = 64,
    parameter integer MAX_MS = 20000
) (
    input wire clk, reset, calibrated, link_up, fault, input_overflow,
    input wire complete, out_empty,
    input wire [7:0] out_free, out_peak,
    input wire start, input wire [127:0] command,
    output reg done, output reg [511:0] result,
    output reg mem_send, output reg [127:0] mem_command,
    input wire mem_done, input wire [127:0] mem_result,
    output wire read_enable,
    input wire stage_full, input wire [11:0] stage_meta,
    input wire [511:0] stage_data,
    output wire stage_read, output wire [4:0] stage_index,
    output reg stage_done,
    output wire [63:0] tdata, output wire [7:0] tkeep,
    output wire tlast, tvalid, input wire tready,
    output reg [63:0] tick,
    output reg [31:0] remaining,
    output reg [31:0] starts,
    output reg overrun
);
    localparam [7:0] ARM=1, OPEN=2, CLOSE=3, RESET_RUN=4, STATUS=5, EVENTS=6;
    localparam [31:0] BAD_ARG=1, BUSY=2, NOT_READY=3, NO_CAPACITY=4;
    reg [7:0] pending;
    reg drain_wait;
    reg [31:0] transfer;
    reg armed, meta_scope, snf;


    reg sending, dropping;
    reg [7:0] word_index, last_word;
    reg [2:0] tail;
    reg [63:0] frame_deadline;
    wire [10:0] last_byte = stage_meta[10:0] - 1'b1;
    wire [8:0] words = {1'b0,last_byte[10:3]}+1'b1;
    // One data cycle per word, with the first beat registered before launch.
    // Guard covers fixed staging and ordinary GT pauses. An arbitrary AXIS
    // stall has no finite bound and is recorded as an overrun.
    wire [31:0] launch_budget = {23'd0,words} + GUARD_TICKS + 2;
    wire stopping = start && (command[7:0] == CLOSE || command[7:0] == RESET_RUN);
    wire launch = read_enable && !stopping && stage_full && !stage_done &&
                  !sending && stage_meta[11] == meta_scope &&
                  remaining >= launch_budget;
    wire advance = tvalid && tready;
    wire [7:0] next_word = word_index + 1'b1;
    wire [63:0] little = stage_data[word_index[2:0]*64+:64];
    wire [2:0] shift_lanes = 3'd0 - tail;
    wire [63:0] valid_tail = little & (64'hffffffffffffffff >> (shift_lanes*8));
    wire expired = remaining == 1;
    wire invalid = !link_up || !calibrated || fault || input_overflow;
    assign read_enable = armed && (!snf || meta_scope || complete) && remaining != 0 && !invalid && !overrun && !dropping;
    assign stage_read = launch || (advance && !tlast && (&word_index[2:0]));
    assign stage_index = launch ? 5'd0 : next_word[7:3];
    assign tvalid = sending;
    assign tlast = word_index == last_word;
    assign tkeep = tlast ? 8'hff << shift_lanes : 8'hff;
    assign tdata = tlast ? valid_tail << (shift_lanes*8) : little;

    // Record control events in the actual application clock domain.
    reg [63:0] event_ticks [0:255];
    reg [7:0] event_types [0:255];
    reg [8:0] events;
    wire [7:0] cursor = command[39:32];
    task record_event(input [7:0] event_type);
        begin
            if (events < 256) begin
                event_ticks[events[7:0]] <= tick;
                event_types[events[7:0]] <= event_type;
                events <= events + 1'b1;
            end
        end
    endtask
    task respond(input [31:0] code, input gate_active);
        begin
            result[31:0] <= code;
            result[95:32] <= tick;
            result[127:96] <= TICKS_PER_MS*1000;
            result[159:128] <= {31'd0,gate_active};
            done <= 1;
        end
    endtask

    always @(posedge clk) begin
        done <= 0;
        mem_send <= 0;
        if (reset) begin
            tick <= 0;
            drain_wait <= 0;
            remaining <= 0;
            pending <= 0;
            starts <= 0;
            events <= 0;
            armed <= 0;
            sending <= 0;
            stage_done <= 0;
            dropping <= 0;
            overrun <= 0;
            word_index <= 0;
            last_word <= 0;
            tail <= 0;
            transfer <= 0;
            result <= 0;
        end else begin
            tick <= tick + 1'b1;
            if (remaining != 0) remaining <= remaining - 1'b1;
            if (invalid || overrun) remaining <= 0;
            if (expired) record_event(7);
            if (!stage_full) stage_done <= 0;
            if (launch) begin
                sending <= 1;
                word_index <= 0;
                last_word <= last_byte[10:3];
                tail <= stage_meta[2:0];
                starts <= starts + 1'b1;
                frame_deadline <= tick + {32'd0,remaining};
            end
            if (sending && tick >= frame_deadline) overrun <= 1;
            if (advance) begin
                word_index <= next_word;
                if (tlast) begin
                    sending <= 0;
                    stage_done <= 1;
                end
            end
            if (dropping && stage_full && !sending) stage_done <= 1;

            if (start) begin
                result <= 0;
                case (command[7:0])
                    ARM: begin
                        if (invalid) respond(NOT_READY,0);
                        else if (armed || sending || !out_empty) respond(BUSY,0);
                        else if (command[95:64] == 0 || command[95:64] > 127 ||
                                 command[95:64] >= out_free ||
                                 command[127:96] < command[95:64]*80 ||
                                 command[127:96] > command[95:64]*1500)
                            respond(NO_CAPACITY,0);
                        else begin
                            pending <= ARM;
                            mem_command <= command;
                            mem_send <= 1;
                            transfer <= command[63:32];
                            snf <= command[9];
                        end
                    end
                    OPEN: begin
                        if (!armed || invalid || overrun) respond(NOT_READY,0);
                        else if (remaining != 0 || sending || (snf && !command[8] && !complete)) respond(BUSY,read_enable);
                        else if (command[63:32] == 0 || command[63:32] > MAX_MS)
                            respond(BAD_ARG,0);
                        else begin
                            remaining <= command[63:32]*TICKS_PER_MS;
                            meta_scope <= command[8];
                            record_event(OPEN);
                            respond(0,1);
                        end
                    end
                    CLOSE: begin
                        remaining <= 0;
                        record_event(CLOSE);
                        respond(0,0);
                    end
                    RESET_RUN: begin
                        remaining <= 0;
                        dropping <= 1;
                        pending <= RESET_RUN;
                        mem_command <= command;
                        mem_send <= 1;
                    end
                    STATUS: begin
                        pending <= STATUS;
                        mem_command <= command;
                        mem_send <= 1;
                    end
                    EVENTS: begin
                        if (command[63:32] < {23'd0,events}) begin
                            result[191:160] <= {24'd0,event_types[cursor]};
                            result[255:192] <= event_ticks[cursor];
                            result[287:256] <= transfer;
                        end
                        respond(0,read_enable);
                    end
                    default: respond(BAD_ARG,0);
                endcase
            end
            // RESET_RUN cannot complete while a previously launched frame is
            // still traversing L2 or GE1. A broken loop causes host timeout.
            if (drain_wait && out_empty && !sending) begin
                drain_wait <= 0;
                dropping <= 0;
                overrun <= 0;
                starts <= 0;
                events <= 0;
                respond(0,0);
            end
            if (mem_done) begin
                case (pending)
                    ARM: begin
                        armed <= 1;
                        record_event(ARM);
                        respond(0,0);
                    end
                    RESET_RUN: begin
                        armed <= 0;
                        drain_wait <= 1;
                    end
                    STATUS: begin
                        result[191:160] <= remaining;
                        result[223:192] <= {24'd0,mem_command[10] ? out_free : mem_result[7:0]};
                        result[255:224] <= {24'd0,mem_command[10] ? out_peak : mem_result[15:8]};
                        result[287:256] <= {27'd0,input_overflow,overrun,fault,link_up,calibrated};
                        result[319:288] <= mem_result[47:16];
                        result[351:320] <= mem_result[79:48];
                        result[383:352] <= mem_result[111:80];
                        result[415:384] <= starts;
                        respond(0,read_enable);
                    end
                    default: ;
                endcase
                pending <= 0;
            end
        end
    end
endmodule
