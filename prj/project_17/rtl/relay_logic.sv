`timescale 1ns/1ps
module relay_logic (
    input wire reset, mac_clk, ui_clk, tx_clk, ctl_clk, ui_reset, calibrated,
    input wire clk_a, clk_c, link_a, link_b, link_c,
    input wire [63:0] c_rx_data, b_rx_data,
    input wire [7:0] c_rx_keep, b_rx_keep,
    input wire b_rx_valid,b_rx_last,c_rx_valid,c_rx_last,
    output wire [63:0] a_tx_data, c_tx_data,
    output wire [7:0] a_tx_keep,c_tx_keep,
    output wire a_tx_valid,a_tx_last,c_tx_valid,c_tx_last,
    input wire a_tx_ready,c_tx_ready,
    output wire [31:0] ack_c_frames, accepted_c, sent_mac, rejected_c, rejected_a,
    output wire [7:0] out_used, out_peak, ingress_used,
    input wire [7:0] gmii_rx,
    input wire gmii_dv, gmii_rx_err,
    output wire [7:0] gmii_tx,
    output wire gmii_en, gmii_tx_err,
    input wire [63:0] opt_rx_data,
    input wire [7:0] opt_rx_keep,
    input wire opt_rx_valid, opt_rx_last,
    output wire [63:0] opt_tx_data,
    output wire [7:0] opt_tx_keep,
    output wire opt_tx_valid, opt_tx_last,
    input wire opt_tx_ready,
    input wire host_start,
    input wire [127:0] host_command,
    output wire host_done, host_busy, host_ready,
    output wire [511:0] host_response,
    output wire [7:0] occupancy,
    output wire [63:0] tick,
    output wire [31:0] remaining,
    output wire [31:0] committed, retired, starts, ack_frames,
    output wire [7:0] faults,
    output wire [31:0] awaddr,
    output wire [7:0] awlen,
    output wire awvalid,
    output wire [511:0] wdata,
    output wire wlast,
    output wire wvalid,
    output wire bready,
    output wire [31:0] araddr,
    output wire [7:0] arlen,
    output wire arvalid,
    output wire rready,
    input wire awready,
    input wire wready,
    input wire [1:0] bresp,
    input wire bvalid,
    input wire arready,
    input wire [511:0] rdata,
    input wire [1:0] rresp,
    input wire rlast,
    input wire rvalid
);
    wire rx_valid, rx_last, rx_bad, mac_valid, mac_last, mac_ready, mac_reset, tx_reset;
    xpm_cdc_async_rst #(.DEST_SYNC_FF(4)) sync_mac_reset
        (.src_arst(reset),.dest_clk(mac_clk),.dest_arst(mac_reset));
    xpm_cdc_async_rst #(.DEST_SYNC_FF(4)) sync_tx_reset
        (.src_arst(reset),.dest_clk(tx_clk),.dest_arst(tx_reset));
    wire [7:0] rx_byte, mac_data;
    relay3_mac mac (
        .clk(mac_clk), .rst(mac_reset), .gmii_rxd(gmii_rx), .gmii_rx_dv(gmii_dv),
        .gmii_rx_er(gmii_rx_err), .gmii_txd(gmii_tx), .gmii_tx_en(gmii_en),
        .gmii_tx_er(gmii_tx_err), .rx_tdata(rx_byte), .rx_tvalid(rx_valid),
        .rx_tlast(rx_last), .rx_tuser(rx_bad), .tx_tdata(mac_data),
        .tx_tvalid(mac_valid), .tx_tready(mac_ready), .tx_tlast(mac_last),
        .tx_tuser(1'b0), .rx_start_packet(), .rx_error_bad_frame(),
        .rx_error_bad_fcs(), .tx_start_packet(), .tx_error_underflow(faults[3])
    );
    wire rst_a,rst_c,link_up,link_a_b,link_c_b;
    xpm_cdc_async_rst #(.DEST_SYNC_FF(4)) sync_a (.src_arst(reset),.dest_clk(clk_a),.dest_arst(rst_a));
    xpm_cdc_async_rst #(.DEST_SYNC_FF(4)) sync_c (.src_arst(reset),.dest_clk(clk_c),.dest_arst(rst_c));
    single_bit a_to_b(clk_a,link_a,tx_clk,link_a_b);
    single_bit c_to_b(clk_c,link_c,tx_clk,link_c_b);
    assign link_up = link_b && link_a_b && link_c_b;

    outlet egress (.reset(reset),.tx_reset(rst_c),.mac_reset(mac_reset),
        .tx_clk(clk_c),.mac_clk(mac_clk),.link_up(link_c),
        .rx_data(c_rx_data),.rx_keep(c_rx_keep),.rx_valid(c_rx_valid),
        .rx_last(c_rx_last),.mac_data(mac_data),.mac_valid(mac_valid),
        .mac_last(mac_last),.mac_ready(mac_ready),.accepted(accepted_c),
        .rejected(rejected_c),.used(out_used),.peak(out_peak),.sent(sent_mac),.overflow(faults[2]));

    wire [63:0] from_mac,from_b;
    wire [59:0] meta_mac,meta_b;
    wire vmac,lmac,amac,vb,lb,ab;
    wire [31:0] bad_ack,bad_return;
    ge_ack ge_receive (.clk(mac_clk),.reset(mac_reset),.armed(1'b1),
        .rx_data(rx_byte),.rx_valid(rx_valid),.rx_last(rx_last),.rx_error(rx_bad),
        .word_data(from_mac),.word_valid(vmac),.word_last(lmac),.word_accept(amac),
        .metadata(meta_mac),.rejected(bad_ack));
    return_path ge_c(.reset(reset),.wclk(mac_clk),.rclk(clk_c),.rreset(rst_c),
        .word_data(from_mac),.word_valid(vmac),.word_last(lmac),.accept(amac),.length(meta_mac[10:0]),
        .overflow(faults[5]),.sent(ack_c_frames),.data(c_tx_data),.keep(c_tx_keep),
        .valid(c_tx_valid),.last(c_tx_last),.ready(c_tx_ready));
    rx_ipv4 b_receive(.clk(tx_clk),.reset(tx_reset),.enable(1'b1),.link_up(link_b),
        .data(b_rx_data),.keep(b_rx_keep),.last(b_rx_last),.valid(b_rx_valid),
        .word_data(from_b),.word_valid(vb),.word_last(lb),.accept(ab),
        .metadata(meta_b),.rejected(bad_return));
    return_path b_a(.reset(reset),.wclk(tx_clk),.rclk(clk_a),.rreset(rst_a),
        .word_data(from_b),.word_valid(vb),.word_last(lb),.accept(ab),.length(meta_b[10:0]),
        .overflow(faults[6]),.sent(ack_frames),.data(a_tx_data),.keep(a_tx_keep),
        .valid(a_tx_valid),.last(a_tx_last),.ready(a_tx_ready));

    // Both source counters advance by one, even across trials. Only clear
    // on external reset. A quiet snapshot is required before the next ARM.
    wire [31:0] received_b,drained_b;
    wire [7:0] peak_b;
    gray_count recv_count(clk_c,accepted_c,tx_clk,received_b);
    gray_count drain_count(mac_clk,sent_mac,tx_clk,drained_b);
    gray_count #(.W(8)) peak_count(clk_c,out_peak,tx_clk,peak_b);
    reg [31:0] baseline;
    reg [31:0] outstanding;
    reg [7:0] free_c;
    reg empty_c;
    wire [31:0] queued_c=received_b-drained_b;
    wire [31:0] inflight=baseline+starts-drained_b;
    always @(posedge tx_clk) begin
        if (tx_reset) begin
            baseline<=0;
            outstanding<=0;
            free_c<=0;
            empty_c<=0;
        end else begin
            if (starts==0) baseline<=drained_b;
            outstanding<= (starts!=0 && inflight>queued_c) ? inflight : queued_c;
            free_c<= outstanding>=128 ? 0 : 8'd128-outstanding[7:0];
            empty_c<= outstanding==0;
        end
    end
    wire out_error, reverse_error;
    reg mac_error;
    always @(posedge mac_clk)
        if (mac_reset) mac_error<=0;
        else if (faults[3] || faults[5]) mac_error<=1;
    single_bit output_fault(clk_c,faults[2] || rejected_c!=0,tx_clk,out_error);
    single_bit return_fault(mac_clk,mac_error,tx_clk,reverse_error);
    wire frame_error,armed_a;
    reg [31:0] reject_base;
    always @(posedge clk_a) if (!armed_a || rst_a) reject_base<=rejected_a;
    single_bit ingress_fault(clk_a,rejected_a!=reject_base,tx_clk,frame_error);
    assign faults[7]=out_error || reverse_error || faults[6] || bad_return!=0;
    wire [63:0] wdata_ingress, rdata_ingress;
    wire [59:0] wmeta, rmeta;
    wire [7:0] index_ingress;
    wire wvalid_ingress, wlast_ingress, waccept_ingress;
    wire rvalid_ingress, ren_ingress, release_ingress;
    wire armed_ui_wire;
    reg armed_ui;
    wire [31:0] rejected;
    wire [7:0] peak;
    wire mem_idle, flushing, mem_release, mem_fault, ge_overflow_tx, fault_tx, calibrated_tx;
    reg ui_ready = 0;
    always @(posedge ui_clk) ui_ready <= calibrated && !ui_reset;

    xpm_cdc_single #(.DEST_SYNC_FF(3), .SRC_INPUT_REG(1), .INIT_SYNC_FF(1))
        arm_sync (.src_clk(ui_clk),.src_in(armed_ui_wire),.dest_clk(clk_a),.dest_out(armed_a));
    rx_ipv4 #(.TARGET(1)) classify (.clk(clk_a),.reset(rst_a),.enable(armed_a),.link_up(link_a),
        .data(opt_rx_data),.keep(opt_rx_keep),.valid(opt_rx_valid),.last(opt_rx_last),
        .word_data(wdata_ingress),.word_valid(wvalid_ingress),.word_last(wlast_ingress),
        .accept(waccept_ingress),.metadata(wmeta),.rejected(rejected_a));
    frame_slots #(.SLOT_LOG2(7), .META_WIDTH(60),.UI_BANKED(1)) ingress (
        .reset(reset), .clear_overflow(!armed_a), .wclk(clk_a), .rclk(ui_clk), .wdata(wdata_ingress),
        .wvalid(wvalid_ingress), .wlast(wlast_ingress),
        .waccept(waccept_ingress && armed_a), .wmeta(wmeta), .wready(), .wused(ingress_used),
        .overflow(faults[0]), .rvalid(rvalid_ingress), .rmeta(rmeta), .rindex(index_ingress),
        .ren(ren_ingress), .release_slot(release_ingress), .rdata(rdata_ingress)
    );
    assign armed_ui_wire = armed_ui && !flushing;
    assign release_ingress = mem_release || (flushing && mem_idle && rvalid_ingress);
    assign faults[1] = mem_fault;

    xpm_cdc_single #(.DEST_SYNC_FF(3), .SRC_INPUT_REG(0), .INIT_SYNC_FF(1))
        overflow_sync (.src_clk(clk_a),.src_in(faults[0]),.dest_clk(tx_clk),.dest_out(ge_overflow_tx));
    xpm_cdc_single #(.DEST_SYNC_FF(3), .SRC_INPUT_REG(0), .INIT_SYNC_FF(1))
        fault_sync (.src_clk(ui_clk),.src_in(mem_fault),.dest_clk(tx_clk),.dest_out(fault_tx));
    xpm_cdc_single #(.DEST_SYNC_FF(3), .SRC_INPUT_REG(0), .INIT_SYNC_FF(1))
        calibrated_gate (.src_clk(ui_clk),.src_in(ui_ready),.dest_clk(tx_clk),.dest_out(calibrated_tx));
    xpm_cdc_single #(.DEST_SYNC_FF(3), .SRC_INPUT_REG(0), .INIT_SYNC_FF(1))
        calibrated_host (.src_clk(ui_clk),.src_in(ui_ready),.dest_clk(ctl_clk),.dest_out(host_ready));

    wire command_start, gate_done, mem_send, mem_done, ui_start;
    wire [127:0] command, mem_command, mem_result, ui_command;
    wire [511:0] gate_response;
    reg ui_done;
    reg [127:0] ui_result;
    exchange #(.RESPONSE_BITS(512)) host_mailbox (
        .reset(reset), .src_clk(ctl_clk), .dst_clk(tx_clk), .src_send(host_start),
        .src_data(host_command), .src_busy(host_busy), .src_done(host_done), .src_result(host_response),
        .dst_start(command_start), .dst_data(command), .dst_done(gate_done), .dst_result(gate_response)
    );
    exchange mem_mailbox (
        .reset(reset), .src_clk(tx_clk), .dst_clk(ui_clk), .src_send(mem_send),
        .src_data(mem_command), .src_busy(), .src_done(mem_done), .src_result(mem_result),
        .dst_start(ui_start), .dst_data(ui_command), .dst_done(ui_done), .dst_result(ui_result)
    );

    wire read_enable, enable_ui, stage_done, stage_done_ui, stage_read, stage_full, stage_full_tx;
    wire [4:0] stage_index;
    wire [11:0] stage_meta, stage_meta_tx;
    wire [511:0] stage_data;
    reg [31:0] transfer_ui, bytes_ui;
    reg [7:0] frames_ui;
    reg [15:0] epoch;
    reg [6:0] flush_count;
    assign flushing = flush_count != 0;
    always @(posedge ui_clk) begin
        ui_done <= 0;
        if (ui_reset) begin
            epoch <= 0;
            flush_count <= 0;
            armed_ui <= 0;
            ui_result <= 0;
        end else if (ui_start) begin
            case (ui_command[7:0])
                1: begin
                    epoch <= epoch + 1'b1;
                    transfer_ui <= ui_command[63:32];
                    frames_ui <= ui_command[71:64];
                    bytes_ui <= ui_command[127:96];
                    armed_ui <= 1;
                    ui_done <= 1;
                end
                4: begin
                    armed_ui <= 0;
                    flush_count <= 1;
                end
                5: begin
                    ui_result <= {16'd0,rejected,retired,committed,peak,8'd128-occupancy};
                    ui_done <= 1;
                end
                default: ui_done <= 1;
            endcase
        end else if (flushing) begin
            if (flush_count < 64) flush_count <= flush_count + 1'b1;
            else if (mem_idle && !rvalid_ingress) begin
                flush_count <= 0;
                ui_done <= 1;
            end
        end
    end

    xpm_cdc_single #(.DEST_SYNC_FF(3), .SRC_INPUT_REG(1), .INIT_SYNC_FF(1))
        read_sync (.src_clk(tx_clk),.src_in(read_enable),.dest_clk(ui_clk),.dest_out(enable_ui));
    xpm_cdc_single #(.DEST_SYNC_FF(3), .SRC_INPUT_REG(0), .INIT_SYNC_FF(1))
        done_sync (.src_clk(tx_clk),.src_in(stage_done),.dest_clk(ui_clk),.dest_out(stage_done_ui));
    xpm_cdc_single #(.DEST_SYNC_FF(5), .SRC_INPUT_REG(0), .INIT_SYNC_FF(1))
        full_sync (.src_clk(ui_clk),.src_in(stage_full),.dest_clk(tx_clk),.dest_out(stage_full_tx));
    xpm_cdc_array_single #(.WIDTH(12), .DEST_SYNC_FF(3), .SRC_INPUT_REG(0), .INIT_SYNC_FF(1))
        meta_sync (.src_clk(ui_clk),.src_in(stage_meta),.dest_clk(tx_clk),.dest_out(stage_meta_tx));
    wire complete_ui,complete_tx;
    single_bit completion(ui_clk,complete_ui,tx_clk,complete_tx);
    ddr_frame_queue fifo (.complete(complete_ui),.epoch(epoch),
        .clk(ui_clk), .reset(ui_reset), .calibrated(calibrated),
        .flush(flushing), .armed(armed_ui), .transfer_id(transfer_ui),
        .expected_frames(frames_ui), .expected_bytes(bytes_ui), .read_enable(enable_ui),
        .ingress_valid(rvalid_ingress), .ingress_meta(rmeta), .ingress_read(ren_ingress),
        .ingress_index(index_ingress), .ingress_data(rdata_ingress), .ingress_release(mem_release),
        .idle(mem_idle), .occupancy(occupancy), .peak(peak), .committed(committed),
        .retired(retired), .rejected(rejected), .fault(mem_fault), .stage_data(stage_data),
        .tx_clk(tx_clk), .stage_read(stage_read), .stage_index(stage_index),
        .stage_full(stage_full), .stage_meta(stage_meta), .stage_done(stage_done_ui),
        .awaddr(awaddr), .awlen(awlen), .awvalid(awvalid), .wdata(wdata), .wlast(wlast), .wvalid(wvalid), .bready(bready), .araddr(araddr), .arlen(arlen), .arvalid(arvalid), .rready(rready), .awready(awready), .wready(wready), .bresp(bresp), .bvalid(bvalid), .arready(arready), .rdata(rdata), .rresp(rresp), .rlast(rlast), .rvalid(rvalid)
    );
    g2 gate (.complete(complete_tx),.out_empty(empty_c),.out_free(free_c),.out_peak(peak_b),.clk(tx_clk), .reset(tx_reset), .calibrated(calibrated_tx), .link_up(link_up),
        .fault(fault_tx || faults[7] || frame_error), .input_overflow(ge_overflow_tx), .start(command_start), .command(command),
        .done(gate_done), .result(gate_response), .mem_send(mem_send), .mem_command(mem_command),
        .mem_done(mem_done), .mem_result(mem_result), .read_enable(read_enable),
        .stage_full(stage_full_tx), .stage_meta(stage_meta_tx), .stage_data(stage_data),
        .stage_read(stage_read), .stage_index(stage_index), .stage_done(stage_done),
        .tdata(opt_tx_data), .tkeep(opt_tx_keep), .tlast(opt_tx_last), .tvalid(opt_tx_valid),
        .tready(opt_tx_ready), .tick(tick), .remaining(remaining), .starts(starts), .overrun(faults[4])
    );
endmodule

module single_bit(input wire s, d, clk, output wire q);
    xpm_cdc_single #(.DEST_SYNC_FF(3),.SRC_INPUT_REG(1),.INIT_SYNC_FF(1))
        sync(.src_clk(s),.src_in(d),.dest_clk(clk),.dest_out(q));
endmodule

module gray_count #(parameter W=32)(input wire s,input wire [W-1:0] d,input wire clk,output wire [W-1:0] q);
    xpm_cdc_gray #(.WIDTH(W),.DEST_SYNC_FF(4),.REG_OUTPUT(1),.INIT_SYNC_FF(1))
        sync(.src_clk(s),.src_in_bin(d),.dest_clk(clk),.dest_out_bin(q));
endmodule
