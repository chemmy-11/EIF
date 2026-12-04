// Aurora RX has no backpressure. Consume one 64-bit beat per clock, including
// contiguous beats and contiguous records. See docs/contracts/prj14_internal_record_v1.md.
`default_nettype none
`include "prj14_pkg.vh"

module record_rx #(
    parameter integer SLOT_WORD_ADDR_W = 8
) (
    input  wire                       clk,
    input  wire                       rst,
    input  wire [63:0]                s_tdata,
    input  wire                       s_tvalid,
    output wire                       s_tready,
    input  wire                       s_tlast,
    input  wire [7:0]                 s_tkeep,
    input  wire [`P14_SLOT_IDX_W-1:0]  rx_slot,
    input  wire                       slot_avail,
    input  wire [31:0]                cur_session,
    input  wire                       sess_chk_en,
    output reg  [SLOT_WORD_ADDR_W-1:0] ram_addr,
    output reg  [63:0]                ram_wdata,
    output reg                        ram_we,
    output reg                        pub_valid,
    output reg  [`P14_SLOT_IDX_W-1:0]  pub_slot,
    output reg  [15:0]                pub_len,
    output reg  [31:0]                pub_seq,
    output reg  [31:0]                pub_session,
    output reg  [7:0]                 pub_type,
    output reg                        err_pulse,
    output reg  [3:0]                 err_code
);
    localparam [3:0] E_MAGIC = 4'd1, E_VERSION = 4'd2, E_TYPE = 4'd3,
                     E_RESVD = 4'd4, E_LEN = 4'd5, E_SHORT = 4'd6,
                     E_CRC = 4'd7, E_SESSION = 4'd8, E_KEEP = 4'd9,
                     E_NOSLOT = 4'd10;
    localparam [1:0] HDR0 = 2'd0, HDR1 = 2'd1, BODY = 2'd2, DRAIN = 2'd3;

    reg [1:0] state;
    reg [7:0] type_q;
    reg [31:0] session_q, seq_q;
    reg [15:0] len_q;
    reg [11:0] remaining; // payload + CRC bytes still on the wire
    reg [SLOT_WORD_ADDR_W-1:0] word_addr;
    reg [31:0] crc_q;

    assign s_tready = !rst;

    function [7:0] low_mask(input [3:0] count);
        begin low_mask = (9'h001 << count) - 9'h001; end
    endfunction

    function [63:0] mask_data(input [63:0] data, input [7:0] mask);
        integer lane;
        begin
            for (lane = 0; lane < 8; lane = lane + 1)
                mask_data[lane*8 +: 8] = mask[lane] ? data[lane*8 +: 8] : 8'd0;
        end
    endfunction

    function [31:0] crc_reflected(input [31:0] seed, input [63:0] data, input integer bits);
        reg [31:0] c;
        integer i;
        begin
            c = seed;
            for (i = 0; i < bits; i = i + 1)
                c = (c >> 1) ^ ((c[0] ^ data[i]) ? 32'hEDB88320 : 32'd0);
            crc_reflected = c;
        end
    endfunction

    // Build constant masks for the linear transform; hardware uses parallel
    // XOR reductions, not a 64-stage serial CRC feedback chain.
    function [63:0] crc_mask(input integer dst);
        reg [31:0] basis;
        integer i;
        begin
            for (i = 0; i < 64; i = i + 1) begin
                basis = crc_reflected(32'd0, 64'd1 << i, 64);
                crc_mask[i] = basis[dst];
            end
        end
    endfunction

    wire [31:0] crc_seed = state == HDR0 ? 32'hFFFFFFFF : crc_q;
    wire [63:0] crc_input = mask_data(s_tdata, s_tkeep) ^ {32'd0, crc_seed};
    wire [31:0] crc_next;
    genvar bit_index;
    generate for (bit_index = 0; bit_index < 32; bit_index = bit_index + 1) begin : gen_crc
        localparam [63:0] MASK = crc_mask(bit_index);
        assign crc_next[bit_index] = ^(crc_input & MASK);
    end endgenerate

    // Including the transmitted little-endian CRC gives a fixed raw residue.
    // Invalid lanes are zeroed above; advance the expected residue by exactly
    // that many zero bytes, keeping the same CRC datapath for every beat.
    localparam [31:0] RESIDUE = 32'hDEBB20E3;
    function [31:0] padded_residue(input [7:0] keep);
        begin
            case (keep)
                8'h01: padded_residue = crc_reflected(RESIDUE, 64'd0, 56);
                8'h03: padded_residue = crc_reflected(RESIDUE, 64'd0, 48);
                8'h07: padded_residue = crc_reflected(RESIDUE, 64'd0, 40);
                8'h0F: padded_residue = crc_reflected(RESIDUE, 64'd0, 32);
                8'h1F: padded_residue = crc_reflected(RESIDUE, 64'd0, 24);
                8'h3F: padded_residue = crc_reflected(RESIDUE, 64'd0, 16);
                8'h7F: padded_residue = crc_reflected(RESIDUE, 64'd0, 8);
                default: padded_residue = RESIDUE;
            endcase
        end
    endfunction

    wire keep_contiguous = (s_tkeep != 8'd0) && ((s_tkeep & (s_tkeep + 8'd1)) == 8'd0);
    wire [15:0] hdr_len = s_tdata[47:32];
    wire final_word = remaining <= 12'd8;
    wire [7:0] expected_keep = final_word ? low_mask(remaining[3:0]) : 8'hFF;
    wire [3:0] payload_bytes = remaining >= 12'd12 ? 4'd8 :
                               remaining > 12'd4 ? remaining[3:0] - 4'd4 : 4'd0;
    reg [3:0] error_now;
    always @* begin
        error_now = 4'd0;
        if (state != DRAIN) begin
            if (!keep_contiguous || (!s_tlast && s_tkeep != 8'hFF))
                error_now = E_KEEP;
            else case (state)
                HDR0: begin
                    if      (s_tlast)                      error_now = E_SHORT;
                    else if (s_tdata[15:0] != `P14_MAGIC) error_now = E_MAGIC;
                    else if (s_tdata[23:16] != `P14_VERSION) error_now = E_VERSION;
                    else if (s_tdata[31:24] > `P14_TYPE_BYE) error_now = E_TYPE;
                end
                HDR1: begin
                    if      (s_tlast) error_now = E_SHORT;
                    else if (s_tdata[63:48] != 16'd0) error_now = E_RESVD;
                    else if (hdr_len > 16'd2048 ||
                             (type_q == `P14_TYPE_DATA  && hdr_len < 16'd20) ||
                             (type_q == `P14_TYPE_HELLO && hdr_len != 16'd8) ||
                             (type_q >  `P14_TYPE_HELLO && hdr_len != 16'd0)) error_now = E_LEN;
                    // D8 会话校验**必须放行 HELLO**：HELLO 的用途就是建立/更换会话，
                    // 它带的正是对端的新会话号。旧实现一刀切按 `session_q != cur_session`
                    // 判，导致单侧重建后对端永远拒收新 HELLO —— 对端手里还是旧会话，
                    // 而唯一能更新它的记录被同一条规则挡在门外，握手永远重建不起来。
                    // 实测（2026-12-04 tb_prj14_dual MODE=2）：A 换会话 0x66F95 后
                    // 每次重试的 HELLO 都在 B 侧被记成一次 E_SESSION，B 的 rx_err 涨到 89。
                    else if (sess_chk_en && type_q != `P14_TYPE_HELLO &&
                             session_q != cur_session) error_now = E_SESSION;
                end
                BODY: begin
                    if      (s_tlast != final_word || s_tkeep != expected_keep) error_now = E_SHORT;
                    // By the first body beat slot_out has had both header beats
                    // to reserve a slot after the preceding publication.
                    else if (!slot_avail) error_now = E_NOSLOT;
                    else if (s_tlast && crc_next != padded_residue(s_tkeep)) error_now = E_CRC;
                end
                default: ;
            endcase
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            state <= HDR0;
            type_q <= 0;
            session_q <= 0;
            seq_q <= 0;
            len_q <= 0;
            remaining <= 0;
            word_addr <= 0;
            crc_q <= 32'hFFFFFFFF;
            ram_addr <= 0;
            ram_wdata <= 0;
            ram_we <= 0;
            pub_valid <= 0;
            pub_slot <= 0;
            pub_len <= 0;
            pub_seq <= 0;
            pub_session <= 0;
            pub_type <= 0;
            err_pulse <= 0;
            err_code <= 0;
        end else begin
            ram_we <= 1'b0;
            pub_valid <= 1'b0;
            err_pulse <= 1'b0;
            if (s_tvalid) begin
                if (state == DRAIN || error_now != 4'd0) begin
                    // Never treat the middle of a bad record as a new header.
                    state <= s_tlast ? HDR0 : DRAIN;
                    if (error_now != 4'd0) begin
                        err_pulse <= 1'b1;
                        err_code <= error_now;
                    end
                end else begin
                    crc_q <= crc_next;
                    case (state)
                        HDR0: begin
                            type_q <= s_tdata[31:24];
                            session_q <= s_tdata[63:32];
                            state <= HDR1;
                        end
                        HDR1: begin
                            seq_q <= s_tdata[31:0];
                            len_q <= hdr_len;
                            remaining <= hdr_len[11:0] + 12'd4;
                            word_addr <= 0;
                            state <= BODY;
                        end
                        BODY: begin
                            if (payload_bytes != 4'd0) begin
                                ram_addr <= word_addr;
                                ram_wdata <= mask_data(s_tdata, low_mask(payload_bytes));
                                ram_we <= 1'b1;
                                word_addr <= word_addr + 1'b1;
                            end
                            if (s_tlast) begin
                                pub_valid <= 1'b1;
                                pub_slot <= rx_slot;
                                pub_len <= len_q;
                                pub_seq <= seq_q;
                                pub_session <= session_q;
                                pub_type <= type_q;
                                state <= HDR0;
                            end else begin
                                remaining <= remaining - 12'd8;
                            end
                        end
                        default: state <= HDR0;
                    endcase
                end
            end
        end
    end
endmodule
`default_nettype wire
