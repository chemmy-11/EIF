`timescale 1ns/1ps
// Four-phase command mailbox. The sender holds payload until the response,
// and the receiver holds its response until the requester drops its level.
// Two extra request stages establish a stable capture window for both buses.
module exchange #(
    parameter integer REQUEST_BITS=128, RESPONSE_BITS=128
) (
    input wire reset, src_clk, dst_clk,
    input wire src_send,
    input wire [REQUEST_BITS-1:0] src_data,
    output reg src_busy, src_done,
    output reg [RESPONSE_BITS-1:0] src_result,
    output reg dst_start,
    output reg [REQUEST_BITS-1:0] dst_data,
    input wire dst_done,
    input wire [RESPONSE_BITS-1:0] dst_result
);
    reg request=0, acknowledge=0, executing=0;
    reg [REQUEST_BITS-1:0] request_hold;
    // Preserve separately registered response bits through optimization.
    // Merging equal bits before the synchronizer creates parallel sampling
    // of a single asynchronous transition.
    (* DONT_TOUCH="TRUE" *) reg [RESPONSE_BITS-1:0] result_hold;
    wire request_sync, acknowledge_sync, src_reset, dst_reset;
    wire [REQUEST_BITS-1:0] request_bus;
    wire [RESPONSE_BITS-1:0] result_bus;

    xpm_cdc_async_rst #(.DEST_SYNC_FF(4)) source_reset
        (.src_arst(reset),.dest_clk(src_clk),.dest_arst(src_reset));
    xpm_cdc_async_rst #(.DEST_SYNC_FF(4)) destination_reset
        (.src_arst(reset),.dest_clk(dst_clk),.dest_arst(dst_reset));
    xpm_cdc_single #(.DEST_SYNC_FF(5), .SRC_INPUT_REG(0), .INIT_SYNC_FF(1))
        c_req (.src_clk(src_clk),.src_in(request),.dest_clk(dst_clk),.dest_out(request_sync));
    xpm_cdc_single #(.DEST_SYNC_FF(5), .SRC_INPUT_REG(0), .INIT_SYNC_FF(1))
        c_ack (.src_clk(dst_clk),.src_in(acknowledge),.dest_clk(src_clk),.dest_out(acknowledge_sync));
    xpm_cdc_array_single #(.WIDTH(REQUEST_BITS), .DEST_SYNC_FF(3), .SRC_INPUT_REG(0), .INIT_SYNC_FF(1))
        c_arg (.src_clk(src_clk),.src_in(request_hold),.dest_clk(dst_clk),.dest_out(request_bus));
    xpm_cdc_array_single #(.WIDTH(RESPONSE_BITS), .DEST_SYNC_FF(3), .SRC_INPUT_REG(0), .INIT_SYNC_FF(1))
        c_res (.src_clk(dst_clk),.src_in(result_hold),.dest_clk(src_clk),.dest_out(result_bus));

    always @(posedge src_clk) begin
        src_done <= 0;
        if (src_reset) begin
            request <= 0;
            src_busy <= 0;
        end else if (request && acknowledge_sync) begin
            src_result <= result_bus;
            src_done <= 1;
            request <= 0;
        end else if (src_busy && !request && !acknowledge_sync) begin
            src_busy <= 0;
        end else if (!src_busy && src_send) begin
            request_hold <= src_data;
            request <= 1;
            src_busy <= 1;
        end
    end

    always @(posedge dst_clk) begin
        dst_start <= 0;
        if (dst_reset) begin
            acknowledge <= 0;
            executing <= 0;
        end else if (acknowledge) begin
            if (!request_sync) acknowledge <= 0;
        end else if (executing) begin
            if (dst_done) begin
                result_hold <= dst_result;
                acknowledge <= 1;
                executing <= 0;
            end
        end else if (request_sync) begin
            dst_data <= request_bus;
            dst_start <= 1;
            executing <= 1;
        end
    end
endmodule
