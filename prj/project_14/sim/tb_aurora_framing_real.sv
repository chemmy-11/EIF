`timescale 1ns/1ps
module tb_aurora_framing_real;
    logic refclk=0, initclk=0, pma=1, reset=1;
    always #3.2 refclk = ~refclk;
    always #5.0 initclk = ~initclk;
    wire [1:0] serial_p, serial_n;
    wire [1:0] user_clk, up, hard_err, soft_err;

    function automatic integer num_bytes(input integer frame);
        return 17 + (frame % 8);
    endfunction

    function automatic [7:0] pattern(input integer src, frame, index);
        return 8'h53 + src*8'h71 + frame*8'h2d + index*8'h97;
    endfunction

    logic [1:0] sent=0, checked=0, saw_stall=0;
    for (genvar i=0; i<2; i++) begin : endpt
        localparam integer peer = 1-i;
        wire [0:63] ip_tx_data, ip_rx_data;
        wire [0:7] ip_tx_keep, ip_rx_keep;
        wire tx_ready, rx_last, rx_valid;
        wire [63:0] rx_data;
        wire [7:0] rx_keep;
        logic [63:0] tx_data=0;
        logic [7:0] tx_keep=0;
        logic tx_last=0, tx_valid=0;

        prj14_aurora_lanes lanes(tx_data, tx_keep, ip_tx_data, ip_tx_keep,
                                 ip_rx_data, ip_rx_keep, rx_data, rx_keep);
        aurora_64b66b_0_support ip (
            .s_axi_tx_tdata(ip_tx_data), .s_axi_tx_tlast(tx_last),
            .s_axi_tx_tkeep(ip_tx_keep), .s_axi_tx_tvalid(tx_valid), .s_axi_tx_tready(tx_ready),
            .m_axi_rx_tdata(ip_rx_data), .m_axi_rx_tlast(rx_last),
            .m_axi_rx_tkeep(ip_rx_keep), .m_axi_rx_tvalid(rx_valid),
            .rxp(serial_p[peer]), .rxn(serial_n[peer]), .txp(serial_p[i]), .txn(serial_n[i]),
            .gt_refclk1_p(refclk), .gt_refclk1_n(~refclk),
            .hard_err(hard_err[i]), .soft_err(soft_err[i]), .channel_up(up[i]),
            .user_clk_out(user_clk[i]), .reset_pb(reset), .pma_init(pma),
            .gt_rxcdrovrden_in(1'b0), .power_down(1'b0), .loopback(3'b000),
            .s_axi_awaddr(32'd0), .s_axi_awvalid(1'b0),
            .s_axi_wdata(32'd0), .s_axi_wvalid(1'b0), .s_axi_bready(1'b1),
            .s_axi_araddr(32'd0), .s_axi_arvalid(1'b0), .s_axi_rready(1'b1), .init_clk(initclk)
        );

        logic pending = 0;
        logic [72:0] held;
        always @(posedge user_clk[i]) begin
            if (up[i] && hard_err[i]) $fatal(1,"GT hard error end %0d",i);
            if (up[i] && pending && ({tx_last,tx_keep,tx_data} !== held || !tx_valid))
                $fatal(1,"TX changed under stall end %0d",i);
            pending <= up[i] && tx_valid && !tx_ready;
            held <= {tx_last,tx_keep,tx_data};
            if (up[i] && tx_valid && !tx_ready) saw_stall[i] = 1;
        end

        initial begin : source
            wait (&up);
            @(negedge user_clk[i]);
            for (integer f = 0; f < 128; f++) begin
                for (integer base = 0; base < num_bytes(f); base += 8) begin
                    tx_last = base + 8 >= num_bytes(f);
                    for (integer lane = 0; lane < 8; lane++) begin
                        tx_keep[lane] = base+lane < num_bytes(f);
                        tx_data[lane*8+:8] = pattern(i,f,base+lane);
                        if (ip_tx_keep[lane] === 1'bx) $fatal(1,"TX unknown keep");
                    end
                    tx_valid = 1;
                    do @(posedge user_clk[i]); while (tx_ready !== 1'b1);
                    @(negedge user_clk[i]);
                end
            end
            tx_valid = 0;
            sent[i] = 1;
        end

        integer frames=0, pos=0;
        always @(posedge user_clk[i]) begin : sink
            integer remaining, used;
            if (up[i] && rx_valid) begin
                if (frames >= 128) $fatal(1,"Unexpected extra optical frame");
                remaining = num_bytes(frames)-pos;
                used = remaining < 8 ? remaining : 8;
                if (rx_last !== (remaining <= 8) ||
                    (rx_last && rx_keep !== ((9'd1 << used)-1'b1)))
                    $fatal(1,"end %0d frame %0d remaining %0d keep=%02h last=%b",
                        i,frames,remaining,rx_keep,rx_last);
                for (integer lane=0; lane<used; lane++)
                    if (rx_data[lane*8+:8] !== pattern(peer,frames,pos+lane))
                        $fatal(1,"end %0d frame %0d byte %0d got=%02h wanted=%02h",
                            i,frames,pos+lane,rx_data[lane*8+:8],pattern(peer,frames,pos+lane));
                if (rx_last) begin
                    frames = frames + 1;
                    pos = 0;
                    if (frames == 128) checked[i] = 1;
                end else pos = pos + used;
            end
        end
    end

    initial begin
        #2000 pma=0;
        #2000 reset=0;
        wait (&up);
        $display("OPTICAL_UP time=%0t",$time);
        wait (&sent && &checked);
        #1000;
        if (saw_stall !== 2'b11) $fatal(1,"TX ready stall coverage %b",saw_stall);
        $display("TEST_PASS REAL_AURORA frames=128 per direction, all TKEEP residues, TX ready stalls");
        $finish;
    end

    initial begin
        #1000000;
        $fatal(1,"Real Aurora timeout up=%b sent=%b checked=%b stalls=%b",up,sent,checked,saw_stall);
    end
endmodule
