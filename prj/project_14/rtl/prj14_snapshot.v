`default_nettype none

module prj14_snapshot #(
    parameter integer MAC_WIDTH = 480,
    parameter integer AUR_WIDTH = 512
) (
    input wire clk_mac, clk_aur,
    input wire command,
    input wire [MAC_WIDTH-1:0] stats_mac,
    input wire [AUR_WIDTH-1:0] stats_aur,
    output reg [MAC_WIDTH-1:0] mac_sample = 0,
    output reg [AUR_WIDTH-1:0] aur_sample = 0,
    output reg [31:0] mac_generation = 0,
    output reg [31:0] aur_generation = 0,
    output wire ready
);
    // Snapshot payload remains in the clock domain that owns it. Its VIO
    // presents held values until the next request. Only one toggle crosses
    // in each direction, so the status detects missing clocks and stale banks.
    reg request = 0;
    reg acknowledge = 0;
    (* ASYNC_REG = "TRUE" *) reg [1:0] req_mac = 0;
    (* ASYNC_REG = "TRUE" *) reg [1:0] ack_aur = 0;
    always @(posedge clk_aur) begin
        ack_aur <= {ack_aur[0], acknowledge};
        if (command != request && ready) begin
            request <= command;
            aur_sample <= stats_aur;
            aur_generation <= aur_generation + 1;
        end
    end
    always @(posedge clk_mac) begin
        req_mac <= {req_mac[0], request};
        if (req_mac[1] != acknowledge) begin
            acknowledge <= req_mac[1];
            mac_sample <= stats_mac;
            mac_generation <= mac_generation + 1;
        end
    end
    assign ready = request == ack_aur[1];
endmodule

`default_nettype wire
