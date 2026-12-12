`timescale 1ns/1ps
// Capture the IPv4 bytes in parallel with validation. Storage commits only at
// physical end-of-frame, after the MAC has checked the received FCS.
module ge_ack (
    input wire clk, reset, armed,
    input wire [7:0] rx_data,
    input wire rx_valid, rx_last, rx_error,
    output reg [63:0] word_data,
    output reg word_valid, word_last, word_accept,
    output wire [59:0] metadata,
    output reg [31:0] rejected
);
    reg [11:0] pos;
    reg [15:0] length, udp_length;
    reg [31:0] frame_count, fragment;
    reg [31:0] transfer;
    reg [63:0] assembly;
    reg [7:0] kind;
    reg [19:0] header_sum;
    reg [7:0] ip_high;
    reg candidate, syntax_ok, authorized;
    reg [31:0] crc, wire_crc, payload_length;
    function automatic [31:0] crc_byte(input [31:0] previous, input [7:0] value);
        reg [31:0] next_crc;
        integer bit_number;
        begin
            next_crc = previous ^ {24'd0,value};
            for (bit_number=0; bit_number<8; bit_number=bit_number+1)
                next_crc = (next_crc >> 1) ^ (next_crc[0] ? 32'hedb88320 : 32'd0);
            crc_byte = next_crc;
        end
    endfunction
    wire [11:0] ip_pos = pos - 12'd14;
    wire [2:0] lane = ip_pos[2:0];
    reg [63:0] updated_word;
    always @* begin
        updated_word = assembly;
        updated_word[lane*8 +: 8] = rx_data;
    end
    wire [16:0] checksum_fold = {1'b0, header_sum[15:0]} + {13'd0, header_sum[19:16]};
    wire [15:0] checksum = checksum_fold[15:0] + checksum_fold[16];
    wire length_ok = length >= 80 && length <= 1500 && udp_length == length - 16'd20;
    reg [31:0] transfer_snapshot;
    reg [7:0] count_snapshot, fragment_snapshot;
    reg meta_snapshot;
    reg [10:0] length_snapshot;
    assign metadata = {transfer_snapshot, count_snapshot, fragment_snapshot, meta_snapshot, length_snapshot};
    // For an ACK with no padding the last CRC byte and EOF coincide.
    // wire_crc is updated by nonblocking assignment; include the live byte.
    wire [31:0] received_crc = pos==93 ? {wire_crc[23:0],rx_data} : wire_crc;
    wire gpp_ok = length == 80 && frame_count > 0 && frame_count <= 127 &&
                  (kind == 3 && (fragment == 32'hffffffff || fragment < frame_count)) &&
                  payload_length == {16'd0,length}-32'd80 &&
                  ~crc == received_crc;

    always @(posedge clk) begin
        word_valid <= 0;
        word_last <= 0;
        word_accept <= 0;
        if (reset) begin
            pos <= 0;
            candidate <= 1;
            syntax_ok <= 1;
            header_sum <= 0;
            assembly <= 0;
            length <= 0;
            rejected <= 0;
            crc <= 32'hffffffff;
        end else if (rx_valid) begin
            if (pos == 0) authorized <= armed;
            if ((pos >= 42 && pos < 90) || (pos >= 94 && ip_pos < length))
                crc <= crc_byte(crc,rx_data);
            case (pos)
                0, 1, 2, 3, 4, 5: if (rx_data != (48'h020000000b01 >> ((5-pos)*8) & 8'hff))
                                      candidate <= 0;
                12: if (rx_data != 8'h08) candidate <= 0;
                13: if (rx_data != 8'h00) candidate <= 0;
                14: if (rx_data != 8'h45) syntax_ok <= 0;
                16: length[15:8] <= rx_data;
                17: length[7:0] <= rx_data;
                20: if ((rx_data & 8'hbf) != 0) syntax_ok <= 0;
                21: if (rx_data != 0) syntax_ok <= 0;
                23: if (rx_data != 17) candidate <= 0;
                26, 27, 28, 29: if (rx_data != (32'h0a0a0002 >> ((29-pos)*8) & 8'hff))
                                      candidate <= 0;
                30, 31, 32, 33: if (rx_data != (32'h0a0a0001 >> ((33-pos)*8) & 8'hff))
                                      candidate <= 0;
                34, 36: if (rx_data != 8'hb7) candidate <= 0;
                35, 37: if (rx_data != 8'h99) candidate <= 0;
                38: udp_length[15:8] <= rx_data;
                39: udp_length[7:0] <= rx_data;
                42: if (rx_data != "G") candidate <= 0;
                43, 44: if (rx_data != "P") candidate <= 0;
                45: if (rx_data != "2") candidate <= 0;
                46: if (rx_data != 1) syntax_ok <= 0;
                47: kind <= rx_data;
                48: if (rx_data != 2) syntax_ok <= 0;
                49: if (rx_data != 0) syntax_ok <= 0;
                74, 75, 76, 77: transfer <= {transfer[23:0], rx_data};
                78, 79, 80, 81: fragment <= {fragment[23:0], rx_data};
                82, 83, 84, 85: frame_count <= {frame_count[23:0], rx_data};
                86, 87, 88, 89: payload_length <= {payload_length[23:0],rx_data};
                90, 91, 92, 93: wire_crc <= {wire_crc[23:0],rx_data};
                default: ;
            endcase
            if (pos >= 14 && pos < 34) begin
                if (!pos[0]) ip_high <= rx_data;
                else header_sum <= header_sum + {4'd0, ip_high, rx_data};
            end
            if (pos >= 14 && ip_pos < 1500 && candidate) begin
                if (ip_pos < length || pos < 18)
                    assembly <= lane == 7 ? 64'd0 : updated_word;
                if (authorized && lane == 7 && ip_pos + 1 < length && !rx_last) begin
                    word_data <= updated_word;
                    word_valid <= 1;
                end
                // Save the true terminal word through any Ethernet padding.
                if (ip_pos + 1 == length)
                    assembly <= updated_word;
            end
            if (rx_last) begin
                if (authorized && pos >= 14) begin
                    word_valid <= 1;
                    word_last <= 1;
                    word_data <= ip_pos + 1 == length ? updated_word : assembly;
                    word_accept <= candidate && syntax_ok && !rx_error && length_ok &&
                                   checksum == 16'hffff && gpp_ok && ip_pos + 1 >= length;
                    transfer_snapshot <= transfer;
                    count_snapshot <= frame_count[7:0];
                    fragment_snapshot <= fragment[7:0];
                    meta_snapshot <= kind == 1;
                    length_snapshot <= length[10:0];
                end
                if (candidate && (rx_error || !length_ok || !syntax_ok ||
                    checksum != 16'hffff || !gpp_ok || ip_pos + 1 < length))
                    rejected <= rejected + 1'b1;
                pos <= 0;
                crc <= 32'hffffffff;
                header_sum <= 0;
                candidate <= 1;
                syntax_ok <= 1;
                length <= 0;
                assembly <= 0;
            end else if (!(&pos)) pos <= pos + 1'b1;
        end
    end
endmodule
