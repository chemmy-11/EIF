`timescale 1ns/1ps
module tb_aurora;
    reg ref_clk=0, init_clk=0, pma=1, reset=1;
    always #3.2 ref_clk=~ref_clk;
    always #5 init_clk=~init_clk;
    wire [3:0] serial_p, serial_n, up, clk, finished;
    `include "fixture_path.svh"

    wire refclk,qclk,qref,qlock,qlost,reset_b,reset_c;
    for (genvar end_id=0; end_id<4; end_id++) begin:endpoint
        localparam PEER=end_id^1;
        wire [63:0] rx_data;
        wire [7:0] rx_keep;
        wire rx_last, rx_valid, tx_ready, hard_err;
        reg [63:0] tx_data=0;
        reg [7:0] tx_keep=0;
        reg tx_valid=0, tx_last=0, checked=0;
        reg [72:0] send_vector [0:127], receive_vector [0:127];
        reg [72:0] expected;
        reg [63:0] mask;
        integer frame=0, count=0;
        assign finished[end_id]=checked;

        wire local_reset;
        xpm_cdc_async_rst #(.DEST_SYNC_FF(4)) local_sync(.src_arst(reset),.dest_clk(clk[end_id]),.dest_arst(local_reset));
        if (end_id==0) begin:source_gt
        aurora_64b66b_0_support_ext ip (
            .s_axi_tx_tdata(tx_data), .s_axi_tx_tlast(tx_last), .s_axi_tx_tkeep(tx_keep),
            .s_axi_tx_tvalid(tx_valid), .s_axi_tx_tready(tx_ready),
            .m_axi_rx_tdata(rx_data), .m_axi_rx_tlast(rx_last), .m_axi_rx_tkeep(rx_keep),
            .m_axi_rx_tvalid(rx_valid), .rxp(serial_p[PEER]), .rxn(serial_n[PEER]),
            .txp(serial_p[end_id]), .txn(serial_n[end_id]), .gt_refclk1_p(ref_clk),
            .gt_refclk1_n(~ref_clk), .channel_up(up[end_id]), .hard_err(hard_err),
            .user_clk_out(clk[end_id]), .reset_pb(local_reset), .pma_init(pma), .init_clk(init_clk),
            .power_down(1'b0), .loopback(3'b000), .gt_rxcdrovrden_in(1'b0),
            .s_axi_awaddr(32'd0), .s_axi_awvalid(1'b0), .s_axi_wdata(32'd0),
            .s_axi_wstrb(4'd0), .s_axi_wvalid(1'b0), .s_axi_bready(1'b1),
            .s_axi_araddr(32'd0), .s_axi_arvalid(1'b0), .s_axi_rready(1'b1), .ext_qpllreset_in(1'b0)
        );
        end else if (end_id==1) begin:relay_a
        aurora_64b66b_0_support_ext ip (
            .s_axi_tx_tdata(tx_data), .s_axi_tx_tlast(tx_last), .s_axi_tx_tkeep(tx_keep),
            .s_axi_tx_tvalid(tx_valid), .s_axi_tx_tready(tx_ready),
            .m_axi_rx_tdata(rx_data), .m_axi_rx_tlast(rx_last), .m_axi_rx_tkeep(rx_keep),
            .m_axi_rx_tvalid(rx_valid), .rxp(serial_p[PEER]), .rxn(serial_n[PEER]),
            .txp(serial_p[end_id]), .txn(serial_n[end_id]), .gt_refclk1_p(ref_clk),
            .gt_refclk1_n(~ref_clk), .channel_up(up[end_id]), .hard_err(hard_err),
            .user_clk_out(clk[end_id]), .reset_pb(local_reset), .pma_init(pma), .init_clk(init_clk),
            .power_down(1'b0), .loopback(3'b000), .gt_rxcdrovrden_in(1'b0),
            .s_axi_awaddr(32'd0), .s_axi_awvalid(1'b0), .s_axi_wdata(32'd0),
            .s_axi_wstrb(4'd0), .s_axi_wvalid(1'b0), .s_axi_bready(1'b1),
            .s_axi_araddr(32'd0), .s_axi_arvalid(1'b0), .s_axi_rready(1'b1), .ext_qpllreset_in(reset_b || reset_c),
            .refclk1_out(refclk),.gt_qpllclk_quad1_out(qclk),.gt_qpllrefclk_quad1_out(qref),
            .gt_qplllock_quad1_out(qlock),.gt_qpllrefclklost_quad1_out(qlost)
        );
        end else if (end_id==2) begin:relay_b
        aurora_64b66b_1_support_shared ip (
            .s_axi_tx_tdata(tx_data), .s_axi_tx_tlast(tx_last), .s_axi_tx_tkeep(tx_keep),
            .s_axi_tx_tvalid(tx_valid), .s_axi_tx_tready(tx_ready),
            .m_axi_rx_tdata(rx_data), .m_axi_rx_tlast(rx_last), .m_axi_rx_tkeep(rx_keep),
            .m_axi_rx_tvalid(rx_valid), .rxp(serial_p[PEER]), .rxn(serial_n[PEER]),
            .txp(serial_p[end_id]), .txn(serial_n[end_id]), .channel_up(up[end_id]), .hard_err(hard_err),
            .user_clk_out(clk[end_id]), .reset_pb(local_reset), .pma_init(pma), .init_clk(init_clk),
            .loopback(3'b000), .refclk1_shared(refclk), .gt_qpllclk_shared(qclk),
            .gt_qpllrefclk_shared(qref), .gt_qplllock_shared(qlock), .gt_qpllrefclklost_shared(qlost),
            .gt_to_common_qpllreset_out(reset_b)
        );
        end else if (end_id==3) begin:relay_c
        aurora_64b66b_2_support_shared ip (
            .s_axi_tx_tdata(tx_data), .s_axi_tx_tlast(tx_last), .s_axi_tx_tkeep(tx_keep),
            .s_axi_tx_tvalid(tx_valid), .s_axi_tx_tready(tx_ready),
            .m_axi_rx_tdata(rx_data), .m_axi_rx_tlast(rx_last), .m_axi_rx_tkeep(rx_keep),
            .m_axi_rx_tvalid(rx_valid), .rxp(serial_p[PEER]), .rxn(serial_n[PEER]),
            .txp(serial_p[end_id]), .txn(serial_n[end_id]), .channel_up(up[end_id]), .hard_err(hard_err),
            .user_clk_out(clk[end_id]), .reset_pb(local_reset), .pma_init(pma), .init_clk(init_clk),
            .loopback(3'b000), .refclk1_shared(refclk), .gt_qpllclk_shared(qclk),
            .gt_qpllrefclk_shared(qref), .gt_qplllock_shared(qlock), .gt_qpllrefclklost_shared(qlost),
            .gt_to_common_qpllreset_out(reset_c)
        );
        end
        initial begin
            if (end_id%2 == 0) begin
                $readmemh({fixture_directory,"/opt_direction_a.hex"},send_vector);
                $readmemh({fixture_directory,"/opt_direction_b.hex"},receive_vector);
            end else begin
                $readmemh({fixture_directory,"/opt_direction_b.hex"},send_vector);
                $readmemh({fixture_directory,"/opt_direction_a.hex"},receive_vector);
            end
            wait(&up);
            @(negedge clk[end_id]);
            for (integer i=0; i<128 && send_vector[i][71:64] != 0; i++) begin
                {tx_last,tx_keep,tx_data}=send_vector[i];
                tx_valid=1;
                do @(posedge clk[end_id]); while (tx_ready!==1'b1);
                @(negedge clk[end_id]);
            end
            tx_valid=0;
        end
        always @(posedge clk[end_id]) begin
            if (up[end_id] && hard_err) $fatal(1,"GT hard error");
            if (up[end_id] && rx_valid) begin
                expected=receive_vector[count];
                if (expected[71:64] == 0) $fatal(1,"unexpected optical beat");
                for (integer lane=0; lane<8; lane++)
                    mask[lane*8+:8]={8{expected[64+lane]}};
                if ({rx_last,rx_keep} !== expected[72:64] ||
                    (rx_data & mask) !== (expected[63:0] & mask))
                    $fatal(1,"optical mismatch port=%d beat=%d wanted=%h got=%b/%h/%h",
                          end_id,count,expected,rx_last,rx_keep,rx_data);
                if (rx_last) frame++;
                count++;
                if (frame==8) begin checked<=1; $display("R3_GT id=%d frames=%d beats=%d",end_id,frame,count); end
            end
        end
    end
    initial begin
        #2000 pma=0;
        #2000 reset=0;
        wait(&finished);
        #1000;
        $display("PRJ17_AURORA_PASS L1 and L2, four generated GTHE3 endpoints, both directions, all 8 terminal alignments");
        $finish;
    end
    // The generated GTHE3 pair normally completes training near 669 us.
    initial begin #(1500us); $fatal(1,"Aurora timeout up=%b finished=%b",up,finished); end
endmodule
