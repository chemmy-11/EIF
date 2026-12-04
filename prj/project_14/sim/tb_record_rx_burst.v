`timescale 1ns/1ps
`default_nettype none
`include "prj14_pkg.vh"

// One unbroken Aurora RX burst. Drive every clock without observing ready.
module tb_record_rx_burst;
    reg clk = 0;
    always #3.2 clk = ~clk;
    reg rst = 1;
    reg [63:0] data = 0;
    reg valid = 0, last = 0, slot_avail = 1;
    reg [7:0] keep = 0;
    localparam [31:0] SESSION = 32'h0000_ABCD;
    wire ready, we, pub, err;
    wire [3:0] code;
    wire [7:0] addr, pub_type;
    wire [63:0] word_data;
    wire [15:0] pub_len;
    wire [31:0] pub_seq, pub_session;
    wire [4:0] pub_slot;
    record_rx dut (
        .clk(clk), .rst(rst), .s_tdata(data), .s_tvalid(valid),
        .s_tready(ready), .s_tlast(last), .s_tkeep(keep), .rx_slot(5'd7),
        .slot_avail(slot_avail), .cur_session(SESSION), .sess_chk_en(1'b1),
        .ram_addr(addr), .ram_wdata(word_data), .ram_we(we),
        .pub_valid(pub), .pub_slot(pub_slot), .pub_len(pub_len), .pub_seq(pub_seq),
        .pub_session(pub_session), .pub_type(pub_type), .err_pulse(err), .err_code(code)
    );

    localparam NORMAL=0, BAD_CRC=1, BAD_KEEP=2, SHORT=3, WRONG_SESSION=4,
               NO_SLOT=5, BAD_TYPE=6, BAD_RESERVED=7;
    reg [7:0] bytes [0:2067];
    integer cases = 0, beats = 0, accepted = 0, rejected = 0;
    reg [7:0] tails = 0;
    task record(input [7:0] typ, input integer len, input [31:0] seq,
                input integer fault, input [3:0] expected_error);
        integer i, j, lane, offset, nbytes, writes, errors, publishes, word_index;
        reg [31:0] crc, sess;
        reg [63:0] expect_word;
        begin
            sess = fault == WRONG_SESSION ? SESSION ^ 32'h10000 : SESSION;
            bytes[0] = 8'hC3;
            bytes[1] = 8'hA5;
            bytes[2] = 8'h01;
            bytes[3] = fault == BAD_TYPE ? 8'h80 : typ;
            for (i = 0; i < 4; i = i + 1) begin
                bytes[4+i] = sess[i*8 +: 8];
                bytes[8+i] = seq[i*8 +: 8];
            end
            bytes[12] = len[7:0];
            bytes[13] = len[15:8];
            bytes[14] = fault == BAD_RESERVED ? 8'h01 : 8'h00;
            bytes[15] = 0;
            for (i = 0; i < len; i = i + 1) bytes[16+i] = (i * 19 + seq * 41 + 7) & 255;
            // Serial independent oracle, computing only header and payload.
            crc = 32'hFFFFFFFF;
            for (i = 0; i < len+16; i = i + 1) begin
                crc = crc ^ {24'd0, bytes[i]};
                for (j = 0; j < 8; j = j + 1)
                    crc = (crc >> 1) ^ (crc[0] ? 32'hEDB88320 : 32'd0);
            end
            crc = ~crc;
            for (i = 0; i < 4; i = i + 1) bytes[16+len+i] = crc[i*8 +: 8];
            if (fault == BAD_CRC) bytes[18+len] = bytes[18+len] ^ 8'h08;
            nbytes = fault == SHORT ? 24 : len + 20;
            writes = 0; errors = 0; publishes = 0;
            for (offset = 0; offset < nbytes; offset = offset + 8) begin
                valid = 1;
                slot_avail = fault != NO_SLOT;
                data = ~64'd0; // invalid lanes must not affect CRC or slot pad
                keep = 0;
                last = offset + 8 >= nbytes;
                for (lane = 0; lane < 8 && offset+lane < nbytes; lane = lane + 1) begin
                    data[lane*8 +: 8] = bytes[offset+lane];
                    keep[lane] = 1;
                end
                if (fault == BAD_KEEP && last) keep = 8'h05;
                @(posedge clk); #0.1;
                beats = beats + 1;
                if (ready !== 1'b1) $fatal(1, "TEST_FAIL backpressure at seq=%0d beat=%0d", seq, offset/8);
                if (err) begin
                    errors = errors + 1;
                    if (code !== expected_error) $fatal(1, "TEST_FAIL seq=%0d error=%0d expected=%0d", seq, code, expected_error);
                end
                if (we) begin
                    if (fault == NO_SLOT) $fatal(1, "TEST_FAIL wrote a missing slot");
                    word_index = 16 + writes * 8;
                    expect_word = 0;
                    for (lane = 0; lane < 8 && word_index+lane < 16+len; lane = lane + 1)
                        expect_word[lane*8 +: 8] = bytes[word_index+lane];
                    if (addr !== writes[7:0] || word_data !== expect_word)
                        $fatal(1, "TEST_FAIL seq=%0d addr=%0d data=%h expected addr=%0d data=%h", seq, addr, word_data, writes, expect_word);
                    writes = writes + 1;
                end
                if (pub) begin
                    publishes = publishes + 1;
                    if (!last || expected_error != 0 || pub_type !== typ || pub_session !== SESSION ||
                        pub_seq !== seq || pub_slot !== 5'd7 || pub_len !== len[15:0])
                        $fatal(1, "TEST_FAIL publication seq=%0d typ=%0d len=%0d at byte %0d", pub_seq, pub_type, pub_len, offset);
                    tails[(nbytes-1) % 8] = 1;
                end
            end
            if (expected_error == 0) begin
                if (publishes != 1 || errors != 0 || writes != (len+7)/8)
                    $fatal(1, "TEST_FAIL seq=%0d pubs=%0d errors=%0d writes=%0d", seq, publishes, errors, writes);
                accepted = accepted + 1;
            end else begin
                if (publishes != 0 || errors != 1)
                    $fatal(1, "TEST_FAIL seq=%0d pubs=%0d errors=%0d", seq, publishes, errors);
                rejected = rejected + 1;
            end
            cases = cases + 1;
        end
    endtask

    integer k;
    initial begin
        repeat (4) @(negedge clk);
        rst = 0;
        for (k = 0; k < 8; k = k + 1) record(`P14_TYPE_DATA, 64+k, k, NORMAL, 0);
        record(`P14_TYPE_DATA, 1200, 8, NORMAL, 0);
        record(`P14_TYPE_DATA, 1472, 9, NORMAL, 0);
        record(`P14_TYPE_DATA, 2048, 10, NORMAL, 0);
        record(`P14_TYPE_HELLO, 8, 11, NORMAL, 0);
        record(`P14_TYPE_CREDIT, 0, 12, NORMAL, 0);
        record(`P14_TYPE_ACK, 0, 13, NORMAL, 0);
        record(`P14_TYPE_BYE, 0, 14, NORMAL, 0);
        record(`P14_TYPE_DATA, 64, 15, BAD_CRC, 7);
        record(`P14_TYPE_DATA, 64, 16, BAD_KEEP, 9);
        record(`P14_TYPE_DATA, 64, 17, SHORT, 6);
        record(`P14_TYPE_DATA, 64, 18, WRONG_SESSION, 8);
        record(`P14_TYPE_DATA, 64, 19, NO_SLOT, 10);
        record(`P14_TYPE_DATA, 64, 20, BAD_TYPE, 3);
        record(`P14_TYPE_DATA, 64, 21, BAD_RESERVED, 4);
        record(`P14_TYPE_DATA, 71, 22, NORMAL, 0);
        valid = 0;
        @(posedge clk); #0.1;
        if (tails !== 8'hFF || pub || we || err) $fatal(1, "TEST_FAIL tails=%b stale outputs", tails);
        $display("TEST_PASS cases=%0d beats=%0d good=%0d rejected=%0d tail_mask=%02h", cases, beats, accepted, rejected, tails);
        $finish;
    end
    initial begin
        #100000;
        $fatal(1, "TEST_FAIL watchdog");
    end
endmodule
`default_nettype wire
