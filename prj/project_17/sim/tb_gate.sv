`timescale 1ns/1ps
module tb_gate;
    reg clk=0;
    always #3.2 clk=~clk;
    reg reset=1, start=0, mem_done=0, stage_full=0, tready=1;
    reg [127:0] command=0;
    wire [31:0] remaining, starts;
    wire [511:0] result;
    wire [63:0] tick, tdata;
    wire [7:0] tkeep;
    wire done, stage_done, stage_read, mem_send, tlast, tvalid, read_enable, overrun;
    wire [4:0] stage_index;
    wire [127:0] mem_command;
    reg [11:0] stage_meta=12'd90;
    reg [511:0] stage_data=512'h8877665544332211;
    wire fault=0;
    int words=0;

    g2 #(.TICKS_PER_MS(32), .GUARD_TICKS(4), .MAX_MS(20)) gate (
        .clk(clk), .reset(reset), .complete(1'b1), .out_empty(1'b1), .out_free(8'd128), .out_peak(8'd0), .calibrated(1'b1), .link_up(1'b1),
        .fault(fault), .input_overflow(1'b0), .start(start), .command(command),
        .done(done), .result(result), .mem_send(mem_send), .mem_command(mem_command),
        .mem_done(mem_done), .mem_result(128'd0), .read_enable(read_enable), .stage_full(stage_full),
        .stage_meta(stage_meta), .stage_data(stage_data), .stage_read(stage_read),
        .stage_index(stage_index), .stage_done(stage_done),
        .tdata(tdata), .tkeep(tkeep), .tlast(tlast), .tvalid(tvalid), .tready(tready),
        .tick(tick), .remaining(remaining), .starts(starts), .overrun(overrun)
    );

    always @(posedge clk) begin
        mem_done <= mem_send;
        if (tvalid && tready) words++;
    end

    task automatic apply(input [31:0] op, arg1, arg2, arg3, expected_code, expected_gate);
        @(negedge clk);
        command={arg3,arg2,arg1,op};
        start=1;
        @(negedge clk);
        start=0;
        wait(done);
        @(negedge clk);
        if (result[31:0] != expected_code || result[159:128] != expected_gate ||
            result[95:32] >= tick)
            $fatal(1,"bad APPLIED op=%d code=%d gate=%d tick=%d now=%d",
                   op,result[31:0],result[159:128],result[95:32],tick);
    endtask

    initial begin
        reg [72:0] held;
        repeat(5) @(negedge clk);
        reset=0;
        apply(2,1,0,0,3,0);
        apply(1,4,58,70176,0,0);

        // A complete staged frame cannot start while G2 is closed.
        stage_full=1;
        repeat(10) @(negedge clk);
        if (starts || tvalid) $fatal(1,"closed gate launch");
        stage_full=0;

        // An open gate cannot create a frame. A frame becoming ready too late
        // stays staged until a later window.
        apply(2,1,0,0,0,1);
        wait(remaining<12);
        @(negedge clk);
        stage_full=1;
        wait(remaining==0);
        repeat(10) @(negedge clk);
        if (starts || tvalid) $fatal(1,"launch below budget");

        // Keep the exact first beat through backpressure, CLOSE and the old
        // deadline, then transfer through TLAST and retire the slot once.
        tready=0;
        apply(2,1,0,0,0,1);
        wait(tvalid);
        held={tlast,tkeep,tdata};
        apply(3,0,0,0,0,0);
        repeat(40) begin
            @(negedge clk);
            if (!tvalid || {tlast,tkeep,tdata} !== held) $fatal(1,"stall changed stream");
        end
        if (!overrun || stage_done) $fatal(1,"overrun or early reclaim");
        tready=1;
        wait(stage_done);
        @(negedge clk);
        if (starts != 1 || words != 12 || tvalid) $fatal(1,"truncated or repeated frame");
        stage_full=0;
        apply(4,0,0,0,0,0);
        if (overrun || starts || remaining) $fatal(1,"reset did not close and clear");
        $display("PRJ17_GATE_PASS closed=1 no_data=1 tail_budget=1 close_under_stall=1 overrun=1");
        $finish;
    end
    initial begin #(50us); $fatal(1,"G2 timeout"); end
endmodule
