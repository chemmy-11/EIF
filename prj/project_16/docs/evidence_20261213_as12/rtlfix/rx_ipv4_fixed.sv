// rx_ipv4 candidate fix v2: frame-start (SOP) resynchronisation, gap-free safe.
// D5: beat/good only reset on TLAST, so any valid beat outside a framed burst
// desynchronises the parser. Fix: detect frame start from (a) a gap in `valid`
// OR (b) the previous beat being TLAST -- so back-to-back frames with no idle
// cycle (full-rate streaming, A-S1/A-S2) also resynchronise.
`timescale 1ns/1ps
module rx_ipv4 #(parameter TARGET=0) (
    input wire clk, reset, enable, link_up,
    input wire [63:0] data, input wire [7:0] keep,
    input wire valid, last,
    output reg [63:0] word_data, output reg word_valid, word_last, accept,
    output reg [59:0] metadata, output reg [31:0] rejected
);
    reg [7:0] beat;
    reg good, meta, in_frame, prev_last;
    reg [15:0] length;
    reg [31:0] transfer, fragment, total;
    wire [3:0] nbytes =
        keep==8'hff ? 8 : keep==8'hfe ? 7 : keep==8'hfc ? 6 :
        keep==8'hf8 ? 5 : keep==8'hf0 ? 4 : keep==8'he0 ? 3 :
        keep==8'hc0 ? 2 : keep==8'h80 ? 1 : 0;
    function automatic [31:0] network(input [31:0] d);
        network={d[7:0],d[15:8],d[23:16],d[31:24]};
    endfunction
    // SOP: first valid beat after a gap, or the beat right after a TLAST.
    wire sop = valid && (!in_frame || prev_last);
    wire [7:0] beat_eff = sop ? 8'd0 : beat;
    wire good_eff = sop ? 1'b1 : good;
    wire [11:0] actual = {1'b0,beat_eff,3'd0}+nbytes;
    wire valid_id = total>0 && total<=127 && (meta ? fragment==32'hffffffff : fragment<total);
    wire finish_ok = good_eff && enable && link_up && nbytes!=0 &&
        actual==length && length<=1500 && length>=20 &&
        (!TARGET || (length>=80 && valid_id));
    always @(posedge clk) begin
        word_valid <= 0;
        word_last <= 0;
        accept <= 0;
        if (reset) begin
            beat<=0;
            good<=1;
            rejected<=0;
            in_frame<=0;
            prev_last<=0;
        end else if (!valid) begin
            in_frame<=0;
            prev_last<=0;
        end else begin
            in_frame<=1;
            prev_last<=last;
            if (sop) begin
                beat<=0;
                good<=1;
            end
            word_valid <= 1;
            word_last <= last;
            word_data <= last ? (data >> ((4'd8-nbytes)*8)) : data;
            if (!last) begin
                if (!(&beat_eff)) beat <= beat_eff + 1'b1;
                if (!enable || !link_up || keep!=8'hff || beat_eff>=187) good <= 0;
                case (beat_eff)
                    0: begin
                        length <= {data[23:16],data[31:24]};
                        if (data[7:0]!=8'h45 || (data[55:48]&8'hbf)!=0 || data[63:56]!=0) good<=0;
                    end
                    1: if (TARGET && (data[15:8]!=17 || data[63:32]!=32'h01000a0a)) good<=0;
                    2: if (TARGET && (data[31:0]!=32'h02000a0a || data[63:32]!=32'h99b799b7)) good<=0;
                    3: if (TARGET && (data[63:32]!=32'h32505047 ||
                                      {data[7:0],data[15:8]}!=length-20)) good<=0;
                    4: begin
                        meta <= data[15:8]==1;
                        if (TARGET && data[31:0]!=32'h00020101 && data[31:0]!=32'h00020201) good<=0;
                    end
                    7: transfer<=network(data[63:32]);
                    8: begin
                        fragment<=network(data[31:0]);
                        total<=network(data[63:32]);
                    end
                    default: ;
                endcase
            end else begin
                beat<=0;
                good<=1;
                metadata <= {transfer,total[7:0],fragment[7:0],meta,length[10:0]};
                accept <= finish_ok;
                if (!finish_ok) rejected<=rejected+1'b1;
            end
        end
    end
endmodule
