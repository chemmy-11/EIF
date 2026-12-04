`default_nettype none

module prj14_role (
    input  wire       clk_aur, rst_aur,
    input  wire       clk_mac, rst_mac,
    input  wire [1:0] select_role,
    input  wire       optical_idle, mac_drained,
    output wire       aur_enabled, aur_role,
    output wire       mac_enabled, mac_role,
    output wire       accept_new_tx
);
    // Return-to-zero handshake. Only one of the two request rails can
    // change at a time. Both directions acknowledge the inactive interval
    // before either side can enable the next role.
    reg [1:0] request = 2'b00;
    reg mac_ack = 1'b0;
    reg role_q = 1'b0;
    (* ASYNC_REG = "TRUE" *) reg [1:0] ack_sync = 2'b00;
    (* ASYNC_REG = "TRUE" *) reg [1:0] req_a_sync = 2'b00;
    (* ASYNC_REG = "TRUE" *) reg [1:0] req_b_sync = 2'b00;
    reg mac_role_q = 1'b0;
    wire mac_request = req_a_sync[1] ^ req_b_sync[1];

    always @(posedge clk_aur) begin
        ack_sync <= {ack_sync[0], mac_ack};
        if (rst_aur) request <= 2'b00;
        else if (request == 2'b00) begin
            if (!ack_sync[1] && (select_role == 2'b01 || select_role == 2'b10)) begin
                request <= select_role;
                role_q <= select_role[1];
            end
        end else if (request != select_role && optical_idle)
            request <= 2'b00;
    end

    always @(posedge clk_mac) begin
        req_a_sync <= {req_a_sync[0], request[0]};
        req_b_sync <= {req_b_sync[0], request[1]};
        if (rst_mac) begin
            mac_ack <= 1'b0;
            mac_role_q <= 1'b0;
        end else begin
            if (mac_request && !mac_ack) begin
                mac_role_q <= req_b_sync[1];
                mac_ack <= 1'b1;
            end else if (!mac_request && mac_drained) mac_ack <= 1'b0;
        end
    end

    assign aur_enabled = ack_sync[1];
    assign aur_role = role_q;
    assign mac_enabled = mac_ack;
    assign mac_role = mac_role_q;
    assign accept_new_tx = aur_enabled && (|request) && (request == select_role);
endmodule

`default_nettype wire
