`timescale 1ns/1ps
module tb_queue;
    reg clk=0;
    always #2 clk=~clk;
    reg reset=1, flush=0, ready=0, ingress_valid=0, read_enable=0;
    reg [59:0] ingress_meta;
    reg [63:0] ingress_data;
    reg [63:0] frame_tag;
    reg wr_fault=0, rd_fault=0;
    reg stage_done=0, stage_read=0;
    wire stage_full;
    wire [511:0] stage_data;
    wire [11:0] stage_meta;
    wire ingress_read, ingress_release, idle, fault;
    wire [7:0] ingress_index, occupancy, peak;
    wire [31:0] committed, retired, rejected;
    wire [31:0] awaddr, araddr;
    wire [7:0] awlen, arlen;
    wire [511:0] wdata, rdata;
    wire awvalid, awready, wlast, wvalid, wready, bvalid, bready;
    wire arvalid, arready, rlast, rvalid, rready;
    wire [1:0] bresp, rresp;

    ddr_frame_queue dut (.clk(clk), .reset(reset), .epoch(16'd7), .calibrated(ready), .flush(flush),
        .armed(1'b1), .transfer_id(32'd4), .expected_frames(8'd127), .expected_bytes(32'd10160),
        .read_enable(read_enable), .ingress_valid(ingress_valid), .ingress_meta(ingress_meta),
        .ingress_read(ingress_read), .ingress_index(ingress_index), .ingress_data(ingress_data),
        .ingress_release(ingress_release), .idle(idle), .occupancy(occupancy), .peak(peak),
        .committed(committed), .retired(retired), .rejected(rejected), .fault(fault),
        .stage_data(stage_data), .tx_clk(clk), .stage_read(stage_read), .stage_index(5'd0),
        .stage_full(stage_full), .stage_meta(stage_meta), .stage_done(stage_done),
        .awaddr(awaddr), .awlen(awlen), .awvalid(awvalid), .awready(awready),
        .wdata(wdata), .wlast(wlast), .wvalid(wvalid), .wready(wready), .bresp(bresp),
        .bvalid(bvalid), .bready(bready), .araddr(araddr), .arlen(arlen), .arvalid(arvalid),
        .arready(arready), .rdata(rdata), .rresp(rresp), .rlast(rlast), .rvalid(rvalid), .rready(rready));
    aximodel mem (.*);
    always @(posedge clk) if (ingress_read) ingress_data <= frame_tag + {56'd0,ingress_index};

    task automatic push(input int frame);
        @(negedge clk);
        ingress_meta={32'd4,8'd127,frame[7:0],frame==127,11'd80};
        frame_tag={32'hfedcba98,frame[31:0]};
        ingress_valid=1;
        do @(posedge clk); while (!ingress_release);
        @(negedge clk);
        ingress_valid=0;
    endtask

    task automatic reset_run;
        wait(idle);
        @(negedge clk);
        flush=1;
        @(negedge clk);
        flush=0;
    endtask

    initial begin
        repeat(6) @(negedge clk);
        reset=0;
        repeat(6) @(negedge clk);
        repeat(10) begin
            @(posedge clk);
            if (awvalid || wvalid || arvalid) $fatal(1,"pre-calibration request");
        end
        ready=1;
        for (int index=0; index<128; index++) push(index);
        if (occupancy != 128 || peak != 128 || committed != 128 || dut.tail != 0)
            $fatal(1,"fill or tail wrap");
        push(1);
        if (rejected != 1 || occupancy != 128 || committed != 128) $fatal(1,"full queue overwritten");
        read_enable=1;
        for (int index=0; index<128; index++) begin
            wait(stage_full);
            @(negedge clk);
            stage_read=1;
            @(negedge clk);
            stage_read=0;
            if (stage_data[63:0] !== {32'hfedcba98,index[31:0]} ||
                occupancy != 128-index || stage_meta[10:0] != 80)
                $fatal(1,"queued slot changed index=%0d tag=%h occ=%d",index,stage_data[63:0],occupancy);
            stage_done=1;
            wait(!stage_full);
            @(negedge clk);
            stage_done=0;
        end
        if (occupancy != 0 || retired != 128 || dut.head != 0 || fault)
            $fatal(1,"retire and head wrap");
        read_enable=0;
        reset_run;
        wr_fault=1;
        push(3);
        if (!fault || committed || occupancy) $fatal(1,"failed B published a slot");
        wr_fault=0;
        reset_run;
        push(3);
        if (fault || committed!=1 || occupancy!=1) $fatal(1,"new run not clean");
        rd_fault=1;
        read_enable=1;
        wait(fault);
        if (stage_full || retired || occupancy!=1) $fatal(1,"failed R published or released a slot");
        read_enable=0;
        rd_fault=0;
        reset_run;
        if (fault || occupancy || rejected) $fatal(1,"flush after fault");
        $display("PRJ17_QUEUE_PASS capacity=128 head_tail_wrap=1 full_reject=1 B_error=1 R_error=1 clear=1");
        $finish;
    end
    initial begin #1ms; $fatal(1,"timeout"); end
endmodule
