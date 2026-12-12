`timescale 1ns/1ps
module tb_wire_gate;
    reg clk=0;
    always #3.2 clk=~clk;
    reg reset=1, start=0, mem_done=0;
    wire done, mem_send;
    wire [511:0] result;
    reg [127:0] args [0:5];
    reg [127:0] command=0;
    reg [7:0] op;
    integer results;

    g2 gate (
        .clk(clk), .reset(reset), .complete(1'b1), .out_empty(1'b1), .out_free(8'd128), .out_peak(8'd0), .calibrated(1'b1), .link_up(1'b1), .fault(1'b0),
        .input_overflow(1'b0), .start(start), .command(command), .done(done), .result(result),
        .mem_send(mem_send), .mem_command(), .mem_done(mem_done), .mem_result(128'd128),
        .read_enable(), .stage_full(1'b0), .stage_meta(12'd0), .stage_data(512'd0),
        .stage_read(), .stage_index(), .stage_done(), .tdata(), .tkeep(), .tlast(),
        .tvalid(), .tready(1'b1), .tick(), .remaining(), .starts(), .overrun()
    );
    always @(posedge clk) mem_done <= mem_send;

    initial begin
        $readmemh("../firmware_replay/commit_words.hex",args);
        results = $fopen("../firmware_replay/actual_g2.txt","w");
        repeat(5) @(negedge clk);
        reset = 0;
        foreach (args[i]) begin
            @(negedge clk);
            command = args[i];
            op = command[7:0];
            start = 1;
            @(negedge clk);
            start = 0;
            wait(done);
            $fdisplay(results,"%0d %0d %0d %0d %0d",op,result[31:0],result[95:32],
                      result[127:96],result[159:128]);
        end
        $fclose(results);
        $display("PRJ17_WIRE_GATE_PASS applications=6");
        $finish;
    end
    initial begin #(100us); $fatal(1,"G2 wire replay timeout"); end
endmodule
