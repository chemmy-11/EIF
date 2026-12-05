// GE1 component-mode DDR around the prj13 D-fix receive topology.
// The routed global RXC clocks both the I/O DDR pair and the GMII fabric.
`default_nettype none
module rgmii_if (
    input  wire        clk_ref300,
    input  wire        ref_locked,       // synchronized to cfg_clk by the caller
    input  wire        rst,              // synchronous to the always-running cfg_clk
    input  wire        rst_mac,
    input  wire        rgmii_rxc,
    input  wire [3:0]  rgmii_rxd,
    input  wire        rgmii_rx_ctl,
    output wire        rgmii_txc,
    output wire [3:0]  rgmii_txd,
    output wire        rgmii_tx_ctl,
    output wire        gmii_clk,
    output reg  [7:0]  gmii_rxd = 0,
    output reg         gmii_rx_dv = 0,
    output reg         gmii_rx_er = 0,
    input  wire [7:0]  gmii_txd,
    input  wire        gmii_tx_en,
    input  wire        gmii_tx_er,
    output wire [4:0]  rx_rise,
    output wire [4:0]  rx_fall,
    input  wire        cfg_clk,
    input  wire [2:0]  cfg_command,      // {opcode, toggle}: read=1, set=2, reset to 1250 ps=3
    input  wire [44:0] cfg_taps,         // {RX_CTL, RXD3, RXD2, RXD1, RXD0}
    output reg  [31:0] cfg_status = 32'h52320000,
    output reg  [44:0] tap_before = 0,
    output reg  [44:0] tap_after = 0,
    output reg  [44:0] tap_default = 0
);
    wire clk_125;
    BUFG u_bufg_rxc (.I(rgmii_rxc), .O(clk_125));
    assign gmii_clk = clk_125;

    wire idelay_ready;
    reg lane_reset = 1, ctrl_reset = 1, en_vtc = 1, load = 0;
    reg [44:0] next_taps = 0;
    wire [44:0] read_taps;
    IDELAYCTRL #(.SIM_DEVICE("ULTRASCALE")) u_idelayctrl (
        .RDY(idelay_ready), .REFCLK(clk_ref300), .RST(ctrl_reset)
    );

    wire [4:0] rx_pin = {rgmii_rx_ctl, rgmii_rxd};
    wire [4:0] rx_delayed, q1, q2;
    genvar i;
    generate
        for (i = 0; i < 5; i = i + 1) begin : g_rx_lane
            IDELAYE3 #(
                .DELAY_FORMAT("TIME"), .DELAY_TYPE("VAR_LOAD"), .DELAY_VALUE(1250),
                .DELAY_SRC("IDATAIN"), .REFCLK_FREQUENCY(300.0),
                .SIM_DEVICE("ULTRASCALE"), .UPDATE_MODE("ASYNC")
            ) u_idly (
                .IDATAIN(rx_pin[i]), .DATAOUT(rx_delayed[i]), .DATAIN(1'b0),
                .CLK(cfg_clk), .CE(1'b0), .INC(1'b0), .RST(lane_reset),
                .LOAD(load), .EN_VTC(en_vtc),
                .CNTVALUEIN(next_taps[i*9+:9]), .CNTVALUEOUT(read_taps[i*9+:9]),
                .CASC_IN(1'b0), .CASC_RETURN(1'b0), .CASC_OUT()
            );
            IDDRE1 #(.DDR_CLK_EDGE("SAME_EDGE_PIPELINED"), .IS_CB_INVERTED(1'b1)) u_iddr (
                .C(clk_125), .CB(clk_125), .R(1'b0), .D(rx_delayed[i]),
                .Q1(q1[i]), .Q2(q2[i])
            );
        end
        for (i = 0; i < 4; i = i + 1) begin : g_tx_lane
            ODDRE1 #(.SIM_DEVICE("ULTRASCALE")) u_oddr (
                .C(clk_125), .SR(1'b0), .D1(gmii_txd[i]), .D2(gmii_txd[i+4]),
                .Q(rgmii_txd[i])
            );
        end
    endgenerate
    ODDRE1 #(.SIM_DEVICE("ULTRASCALE")) u_oddr_ctl (
        .C(clk_125), .SR(1'b0), .D1(gmii_tx_en), .D2(gmii_tx_en ^ gmii_tx_er),
        .Q(rgmii_tx_ctl)
    );
    ODDRE1 #(.SIM_DEVICE("ULTRASCALE")) u_oddr_txc (
        .C(clk_125), .SR(1'b0), .D1(1'b1), .D2(1'b0), .Q(rgmii_txc)
    );

    // Four-phase stop/ack. Drain the receive pipeline before acknowledging,
    // and wait for idle again before admitting a new frame after calibration.
    reg stop_rx = 1;
    (* ASYNC_REG = "TRUE" *) reg [1:0] stop_sync = 2'b11;
    reg rx_stopped = 1;
    reg [3:0] idle_cycles = 0;
    reg [3:0] rx_clock_div = 0;
    reg [4:0] rise_sample = 0, fall_sample = 0;
    always @(posedge clk_125) begin
        stop_sync <= {stop_sync[0], stop_rx};
        rx_clock_div <= rx_clock_div + 1'b1;
        rise_sample <= q1;
        fall_sample <= q2;
        if (rst_mac || q1[4] || q2[4]) idle_cycles <= 0;
        else if (!(&idle_cycles)) idle_cycles <= idle_cycles + 1'b1;
        if (rst_mac) rx_stopped <= 1'b1;
        else if (&idle_cycles && !q1[4] && !q2[4])
            rx_stopped <= stop_sync[1];
        gmii_rx_dv <= !rst_mac && !rx_stopped && q1[4];
        gmii_rx_er <= !rst_mac && !rx_stopped && (q1[4] ^ q2[4]);
        gmii_rxd <= {q2[3:0], q1[3:0]};
    end
    assign rx_rise = rise_sample;
    assign rx_fall = fall_sample;

    (* ASYNC_REG = "TRUE" *) reg [1:0] ready_sync = 0, stopped_sync = 0, hb_sync = 0;
    reg hb_seen = 0;
    reg [7:0] hb_age = 8'hff;
    always @(posedge cfg_clk) begin
        ready_sync   <= {ready_sync[0], idelay_ready};
        stopped_sync <= {stopped_sync[0], rx_stopped};
        hb_sync      <= {hb_sync[0], rx_clock_div[3]};
        hb_seen <= hb_sync[1];
        if (rst) hb_age <= 8'hff;
        else if (hb_seen != hb_sync[1]) hb_age <= 0;
        else if (!(&hb_age)) hb_age <= hb_age + 1'b1;
    end
    wire rxc_alive = !(&hb_age);

    // UG571 TIME sequence. The startup reference is captured from the
    // primitive, not calculated from the 300 MHz reference clock. Step
    // every changed lane by <= 8 codes per LOAD and verify frozen readback.
    localparam [4:0] BOOT_HOLD=0, CTRL_RELEASE=1, BOOT_SETTLE=2, IDLE=3,
                     STOP=4, VTC_OFF=5, PLAN_STEP=6, PULSE=7, STEP_SETTLE=8,
                     FINISH_VTC=9, RESUME=10, RESET_LANES=11, FAULT=12, BOOT_WAIT=13;
    localparam [3:0] ERR_NOT_READY=1, ERR_STOP=2, ERR_TAP=3, ERR_READBACK=4,
                     ERR_RESUME=5, ERR_CAL=6;
    reg [4:0] state = BOOT_HOLD;
    reg [18:0] timer = 0;
    reg [7:0] seq = 0;
    reg [3:0] error_code = 0;
    reg seen = 0, active_cmd = 0, baseline_valid = 0;
    reg [1:0] operation = 0;
    reg [44:0] target = 0, prior = 0;
    wire [44:0] stepped;
    wire [4:0] valid_lane;
    function [8:0] step_tap(input [8:0] current_tap, input [8:0] target_tap);
        begin
            if ({1'b0,target_tap} > {1'b0,current_tap} + 10'd8)
                step_tap = current_tap + 9'd8;
            else if ({1'b0,current_tap} > {1'b0,target_tap} + 10'd8)
                step_tap = current_tap - 9'd8;
            else step_tap = target_tap;
        end
    endfunction
    generate
        for (i = 0; i < 5; i = i + 1) begin : g_cal_lane
            assign stepped[i*9+:9] = step_tap(read_taps[i*9+:9], target[i*9+:9]);
            // UG571 quotes up to 65 BISC alignment taps. Keep that region reserved.
            assign valid_lane[i] = cfg_taps[i*9+:9] >= 9'd65;
        end
    endgenerate
    always @(posedge cfg_clk) begin
        cfg_status <= {16'h5232, seq, ready_sync[1], rxc_alive, state != IDLE && state != FAULT,
                       baseline_valid, error_code};
        load <= 0;
        if (rst || !ref_locked) begin
            state <= BOOT_HOLD;
            timer <= 0;
            stop_rx <= 1;
            lane_reset <= 1;
            ctrl_reset <= 1;
            en_vtc <= 1;
            baseline_valid <= 0;
            tap_before <= 0;
            tap_after <= 0;
            tap_default <= 0;
            seen <= cfg_command[0];
            active_cmd <= 0;
            operation <= 0;
            seq <= 0;
            error_code <= 0;
        end else begin
            timer <= timer + 1'b1;
            case (state)
                BOOT_HOLD: if (timer == 19'd63) begin
                    lane_reset <= 0;
                    timer <= 0;
                    state <= CTRL_RELEASE;
                end
                CTRL_RELEASE: if (timer == 19'd15) begin
                    ctrl_reset <= 0;
                    timer <= 0;
                    state <= BOOT_WAIT;
                end
                BOOT_WAIT: if (ready_sync[1]) begin
                    timer <= 0;
                    state <= BOOT_SETTLE;
                end else if (&timer) begin
                    error_code <= ERR_CAL;
                    state <= FAULT;
                    if (active_cmd) seq <= seq + 1'b1;
                    active_cmd <= 0;
                end
                BOOT_SETTLE: if (!ready_sync[1]) begin
                    timer <= 0;
                    state <= BOOT_WAIT;
                end else if (timer == 19'd127) begin
                    timer <= 0;
                    en_vtc <= 0;
                    state <= VTC_OFF;
                end
                IDLE: begin
                    timer <= 0;
                    if (!ready_sync[1]) begin
                        stop_rx <= 1;
                        baseline_valid <= 0;
                        error_code <= ERR_CAL;
                        state <= FAULT;
                    end else if (cfg_command[0] != seen) begin
                        seen <= cfg_command[0];
                        error_code <= 0;
                        if (cfg_command[2:1] == 0 || !rxc_alive) begin
                            seq <= seq + 1'b1;
                            error_code <= ERR_NOT_READY;
                        end else if (cfg_command[2:1] == 2 && !(&valid_lane)) begin
                            seq <= seq + 1'b1;
                            error_code <= ERR_TAP;
                        end else begin
                            operation <= cfg_command[2:1];
                            target <= cfg_taps;
                            stop_rx <= 1;
                            state <= STOP;
                            active_cmd <= 1;
                        end
                    end
                end
                STOP: if (stopped_sync[1] && rxc_alive) begin
                    timer <= 0;
                    en_vtc <= 0;
                    state <= VTC_OFF;
                end else if (timer == 19'd4095) begin
                    stop_rx <= 0;
                    error_code <= ERR_STOP;
                    timer <= 0;
                    state <= RESUME;
                end
                VTC_OFF: if (timer == 19'd11) begin
                    timer <= 0;
                    tap_before <= read_taps;
                    if (operation == 2) state <= PLAN_STEP;
                    else if (operation == 3) begin
                        prior <= read_taps;
                        en_vtc <= 1;
                        state <= RESET_LANES;
                    end else begin
                        tap_after <= read_taps;
                        if (operation == 0) begin
                            tap_default <= read_taps;
                            baseline_valid <= 1;
                            if (active_cmd) tap_before <= prior;
                        end
                        state <= FINISH_VTC;
                    end
                end
                PLAN_STEP: if (read_taps == target) begin
                    tap_after <= read_taps;
                    timer <= 0;
                    state <= FINISH_VTC;
                end else begin
                    next_taps <= stepped;
                    state <= PULSE;
                end
                PULSE: begin
                    load <= 1;
                    timer <= 0;
                    state <= STEP_SETTLE;
                end
                STEP_SETTLE: if (timer == 19'd11) begin
                    if (read_taps == next_taps) state <= PLAN_STEP;
                    else begin
                        tap_after <= read_taps;
                        error_code <= ERR_READBACK;
                        timer <= 0;
                        state <= FINISH_VTC;
                    end
                end
                FINISH_VTC: if (timer == 19'd11) begin
                    en_vtc <= 1;
                    stop_rx <= 0;
                    timer <= 0;
                    state <= RESUME;
                end
                RESUME: if (!stopped_sync[1] || timer == 19'd4095) begin
                    if (stopped_sync[1] && active_cmd && error_code == 0)
                        error_code <= ERR_RESUME;
                    if (active_cmd) seq <= seq + 1'b1;
                    active_cmd <= 0;
                    state <= IDLE;
                end
                RESET_LANES: if (timer == 19'd15) begin
                    lane_reset <= 1;
                    ctrl_reset <= 1;
                    baseline_valid <= 0;
                    timer <= 0;
                    operation <= 0;
                    state <= BOOT_HOLD;
                end
                FAULT: begin
                    // A fresh board reset/reprogram re-establishes delay calibration.
                    stop_rx <= 1;
                    en_vtc <= 1;
                end
                default: state <= FAULT;
            endcase
            if (!ready_sync[1] && (state == VTC_OFF || state == PLAN_STEP ||
                state == PULSE || state == STEP_SETTLE || state == FINISH_VTC)) begin
                stop_rx <= 1;
                baseline_valid <= 0;
                error_code <= ERR_CAL;
                en_vtc <= 1;
                load <= 0;
                state <= FAULT;
                if (active_cmd) seq <= seq + 1'b1;
                active_cmd <= 0;
            end
        end
    end
endmodule
`default_nettype wire
