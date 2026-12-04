// =============================================================================
// record_tx.v — 光段记录发送引擎（字节串行，1 字节/拍）
// -----------------------------------------------------------------------------
// 契约：docs/contracts/prj14_internal_record_v1.md
//   发出「16 B 头 + 负载 + 4 B CRC-32」；64 位 AXIS；记录按拍对齐（末拍 tkeep 收尾）。
//
// 吞吐取舍（写清，避免以后被当成 bug）
//   1 字节/拍 @ 156.25 MHz = 156 MB/s。GE1 千兆线速 125 MB/s，转发只带 IPv4 报文
//   （不含前导/SFD/FCS/IFG），实际约 121 MB/s ⇒ 余量约 1.25×。
//   够跑「GE1 95% 近线速」判据（瓶颈在 GE1 端口），但**没有**把 10 Gb/s 光段用满。
//   拉满光段需要 8 字节/拍的并行 CRC 记录引擎，列 r1 升级项，不在 r0 范围。
//   理由：CRC-32 是串行算法，8 字节/拍要么 8×256 项查表（LUT 代价过大），
//   要么并行展开（156 MHz 下时序风险高）。r0 选可验证的简单形态。
//
// 字节源
//   头 16 B   ：来自 hdr[] 寄存器（发送时按请求字段拼装）
//   DATA 负载 ：来自槽 RAM 的 64 位字，按 (byte_idx-16)&7 选字节
//   HELLO 负载：来自 cap_word（8 B 能力字）
//   CRC 4 B   ：来自 crc_lat（最后一个负载字节后一拍锁存）
// =============================================================================
`default_nettype none

`include "prj14_pkg.vh"

module record_tx #(
    parameter integer SLOT_WORD_ADDR_W = 8          // 每槽 256 × 64 bit = 2 KiB
) (
    input  wire                       clk,
    input  wire                       rst,

    // ---- 发送请求（send_req 单拍脉冲；仅在 !busy 时受理）----
    input  wire                       send_req,
    input  wire [7:0]                 req_type,
    input  wire [`P14_SLOT_IDX_W-1:0]  req_slot,
    input  wire [15:0]                req_len,
    input  wire [31:0]                req_seq,
    input  wire [31:0]                req_session,
    input  wire [15:0]                req_config_id,
    input  wire                       req_role,
    input  wire [63:0]                cap_word,

    // ---- 槽 RAM 读口（64 位字，1 拍延迟）----
    output reg  [SLOT_WORD_ADDR_W-1:0] ram_addr,
    input  wire [63:0]                ram_rdata,

    // ---- 输出 AXIS 64 位 ----
    output reg  [63:0]                m_tdata,
    output reg                        m_tvalid,
    input  wire                       m_tready,
    output reg                        m_tlast,
    output reg  [7:0]                 m_tkeep,

    // ---- 状态 ----
    output reg                        busy,
    output reg                        done_pulse
);

    // ---------------------------------------------------------------- 状态
    localparam [1:0] S_IDLE = 2'd0,
                     S_BODY = 2'd1,   // 头 + 负载
                     S_CLAT = 2'd2,   // 锁存最终 CRC（1 拍）
                     S_CRC  = 2'd3;   // 4 B CRC

    reg [1:0]  state;
    reg [15:0] byte_idx;
    reg [15:0] total_bytes;
    reg [15:0] len_q;
    reg [7:0]  type_q;
    reg [63:0] cap_q;
    reg [7:0]  hdr [0:15];
    reg         clat_seen;
    reg        all_done;

    // CRC
    reg         crc_init;
    reg         crc_valid;
    reg  [7:0]  crc_byte;
    wire [31:0] crc_now;
    reg  [31:0] crc_lat;

    // 拍装配
    reg [63:0] acc_data;
    reg [2:0]  acc_cnt;
    reg        out_pending;

    // ---------------------------------------------------------------- 字节源
    wire is_hdr = (byte_idx < 16'd16);
    wire is_crc = (byte_idx >= (16'd16 + len_q));
    wire is_pl  = ~is_hdr & ~is_crc;

    reg [7:0] src_byte;
    always @* begin
        src_byte = 8'h00;
        if (is_hdr) begin
            src_byte = hdr[byte_idx[3:0]];
        end else if (is_pl) begin
            if (type_q == `P14_TYPE_HELLO) begin
                case (byte_idx - 16'd16)
                    16'd0: src_byte = cap_q[7:0];
                    16'd1: src_byte = cap_q[15:8];
                    16'd2: src_byte = cap_q[23:16];
                    16'd3: src_byte = cap_q[31:24];
                    16'd4: src_byte = cap_q[39:32];
                    16'd5: src_byte = cap_q[47:40];
                    16'd6: src_byte = cap_q[55:48];
                    default: src_byte = cap_q[63:56];
                endcase
            end else begin
                case ((byte_idx - 16'd16) & 16'd7)
                    16'd0: src_byte = ram_rdata[7:0];
                    16'd1: src_byte = ram_rdata[15:8];
                    16'd2: src_byte = ram_rdata[23:16];
                    16'd3: src_byte = ram_rdata[31:24];
                    16'd4: src_byte = ram_rdata[39:32];
                    16'd5: src_byte = ram_rdata[47:40];
                    16'd6: src_byte = ram_rdata[55:48];
                    default: src_byte = ram_rdata[63:56];
                endcase
            end
        end else begin
            case (byte_idx - 16'd16 - len_q)
                16'd0: src_byte = crc_lat[7:0];
                16'd1: src_byte = crc_lat[15:8];
                16'd2: src_byte = crc_lat[23:16];
                default: src_byte = crc_lat[31:24];
            endcase
        end
    end

    wire can_take   = ~out_pending & ~all_done & ((state == S_BODY) | (state == S_CRC));
    wire last_body  = (byte_idx == (16'd15 + len_q));
    wire last_total = (byte_idx == (total_bytes - 16'd1));

    // ---------------------------------------------------------------- 头拼装
    // 全部用非阻塞赋值：与主时序块里 hdr[] 的复位赋值口径一致，
    // 避免同一 reg 混用阻塞/非阻塞（综合与仿真可能不一致）。
    // 头字节从下一拍开始读，所以非阻塞的"晚一拍"不影响正确性。
    task build_hdr;
        begin
            hdr[0]  <= `P14_MAGIC_L;
            hdr[1]  <= `P14_MAGIC_H;
            hdr[2]  <= `P14_VERSION;
            hdr[3]  <= req_type;
            hdr[4]  <= req_session[7:0];
            hdr[5]  <= req_session[15:8];
            hdr[6]  <= req_session[23:16];
            hdr[7]  <= req_session[31:24];
            hdr[8]  <= req_seq[7:0];
            hdr[9]  <= req_seq[15:8];
            hdr[10] <= req_seq[23:16];
            hdr[11] <= req_seq[31:24];
            hdr[12] <= req_len[7:0];
            hdr[13] <= req_len[15:8];
            hdr[14] <= `P14_RESERVED_L;
            hdr[15] <= `P14_RESERVED_H;
            // HELLO 能力字（小端）：role | ver_major(1) | ver_minor(0) | config_id(2B) | 0
            // 位宽必须凑满 64：旧写法 `..., 8'h01, req_role}` 只有 57 位
            // （24+8+8+8+8+1），赋给 64 位 cap_q 时左侧补零，整个字节布局被右移 1 位，
            // 线上发出去的 HELLO 负载变成 0x00000001_4AB40002 之类，对端按契约
            // 解出的 role/ver/config_id 全错 → 握手永远停在 hs_done=0。
            // 实测证据：tb_prj14_dual 的 A tx 第 3 拍（2026-12-04）。
            // 末项必须是 8 位 {7'd0, req_role}，这样 24+8+8+8+8+8 = 64。
            cap_q   <= {24'd0, req_config_id[15:8], req_config_id[7:0],
                        8'h00, 8'h01, {7'd0, req_role}};
        end
    endtask

    // ---------------------------------------------------------------- 主时序
    integer k;
    always @(posedge clk) begin
        if (rst) begin
            state       <= S_IDLE;
            byte_idx    <= 16'd0;
            total_bytes <= 16'd0;
            len_q       <= 16'd0;
            type_q      <= 8'd0;
            cap_q       <= 64'd0;
            m_tdata     <= 64'd0;
            m_tvalid    <= 1'b0;
            m_tlast     <= 1'b0;
            m_tkeep     <= 8'h00;
            out_pending <= 1'b0;
            acc_data    <= 64'd0;
            acc_cnt     <= 3'd0;
            crc_init    <= 1'b0;
            crc_valid   <= 1'b0;
            crc_byte    <= 8'd0;
            crc_lat     <= 32'd0;
            busy        <= 1'b0;
            done_pulse  <= 1'b0;
            all_done    <= 1'b0;
            clat_seen      <= 1'b0;
            ram_addr    <= {SLOT_WORD_ADDR_W{1'b0}};
            for (k = 0; k < 16; k = k + 1) hdr[k] <= 8'h00;
        end else begin
            done_pulse <= 1'b0;
            crc_init   <= 1'b0;
            crc_valid  <= 1'b0;

            // ---- 输出拍被接收 ----
            if (out_pending && m_tready) begin
                out_pending <= 1'b0;
                m_tvalid    <= 1'b0;
                if (m_tlast) begin
                    state      <= S_IDLE;
                    done_pulse <= 1'b1;
                    busy       <= 1'b0;
                    all_done   <= 1'b0;
            clat_seen      <= 1'b0;
                    byte_idx   <= 16'd0;
                end
            end

            case (state)
                // ------------------------------------------------------
                S_IDLE: begin
                    m_tvalid <= 1'b0;
                    m_tlast  <= 1'b0;
                    acc_cnt  <= 3'd0;
                    acc_data <= 64'd0;
                    if (send_req) begin
                        build_hdr;
                        len_q       <= req_len;
                        type_q      <= req_type;
                        total_bytes <= 16'd20 + req_len;
                        byte_idx    <= 16'd0;
                        crc_init    <= 1'b1;
                        all_done    <= 1'b0;
            clat_seen      <= 1'b0;
                        busy        <= 1'b1;
                        ram_addr    <= {SLOT_WORD_ADDR_W{1'b0}};
                        state       <= S_BODY;
                    end
                end

                // ------------------------------------------------------
                S_CLAT: begin
                    // crc_byte / crc_valid 本身是寄存器，CRC 引擎的结果比"取字节"晚一拍：
                    // 最后一个负载字节在 T 拍取，引擎到 T+2 才把它算进 crc_reg。
                    // 首版在 T+1 就锁存，等于把最后一个字节漏在 CRC 之外（实测 TX 发出
                    // 的 CRC 与金向量不符、而负载逐字节正确）。故这里等两拍再锁。
                    if (!clat_seen) begin
                        clat_seen <= 1'b1;
                    end else begin
                        clat_seen <= 1'b0;
                        crc_lat   <= ~crc_now;
                        byte_idx  <= 16'd16 + len_q;
                        state     <= S_CRC;
                    end
                end

                // ------------------------------------------------------
                default: begin
                    if (can_take) begin
                        // 收字节进当前拍。
                        // acc_cnt==0 时必须**整体装入**而不是只写低字节：acc_data 里
                        // 还留着上一拍的字节，部分拍（记录末尾不满 8 字节）若只写低位，
                        // 后面 OR 新字节时会把残留位带出来 —— 实测 G5(len=25) 末字节
                        // 发成 0x97 而期望 0x07，正是残留位污染。
                        if (acc_cnt == 3'd0) begin
                            acc_data <= {56'd0, src_byte};
                        end else begin
                            case (acc_cnt)
                                3'd1: acc_data[15:8]  <= src_byte;
                                3'd2: acc_data[23:16] <= src_byte;
                                3'd3: acc_data[31:24] <= src_byte;
                                3'd4: acc_data[39:32] <= src_byte;
                                3'd5: acc_data[47:40] <= src_byte;
                                3'd6: acc_data[55:48] <= src_byte;
                                default: acc_data[63:56] <= src_byte;
                            endcase
                        end

                        // CRC 只覆盖头与负载
                        if (state == S_BODY) begin
                            crc_valid <= 1'b1;
                            crc_byte  <= src_byte;
                        end

                        // 下一拍的 RAM 字地址（提前一拍，兼容 BRAM 1 拍延迟）
                        if ((byte_idx + 16'd1) >= 16'd16 &&
                            (byte_idx + 16'd1) < (16'd16 + len_q)) begin
                            ram_addr <= (byte_idx + 16'd1 - 16'd16) >> 3;
                        end

                        // 凑满 8 字节或整条记录的末字节 -> 出一拍
                        // 注意 acc_data 的赋值是非阻塞的，本拍刚收的 src_byte 还没写进
                        // acc_data，所以整拍要用 {src_byte, acc_data[55:0]} 拼，
                        // 不能写成 {acc_data[63:8], src_byte}（那会把整拍右移一字节，
                        // 首版就是这样把 magic 打错的）。
                        if ((acc_cnt == 3'd7) || last_total) begin
                            if (acc_cnt == 3'd0) begin
                                // One-byte tail: acc_data still holds the preceding
                                // beat until the nonblocking clear/load takes effect.
                                m_tdata <= {56'd0, src_byte};
                            end else if (acc_cnt == 3'd7) begin
                                m_tdata <= {src_byte, acc_data[55:0]};
                            end else begin
                                // 移位量必须写 {acc_cnt, 3'b000}（= acc_cnt*8）。
                                // 首版写 `acc_cnt * 3'd8`：3'd8 是 3 位字面量，8 装不进
                                // 3 位被截成 0，于是移位恒为 0，部分拍的末字节被 OR 到
                                // bit[7:0] —— 这一个错同时造成了「CRC 高字节恒为 00」
                                // 与「G5(len=25) 末字节 0x9f = 0x07|0x9f」两个现象。
                                m_tdata <= acc_data |
                                           ({56'd0, src_byte} << {acc_cnt, 3'b000});
                            end
                            m_tkeep     <= (acc_cnt == 3'd7) ? 8'hFF
                                        : ((8'h01 << (acc_cnt + 3'd1)) - 8'h01);
                            m_tlast     <= last_total;
                            m_tvalid    <= 1'b1;
                            out_pending <= 1'b1;
                            acc_cnt     <= 3'd0;
                        end else begin
                            acc_cnt <= acc_cnt + 3'd1;
                        end

                        // 字节指针推进 / 状态迁移
                        if (state == S_BODY) begin
                            if (last_body) begin
                                state <= S_CLAT;               // 先锁 CRC，再发 CRC 字节
                            end else begin
                                byte_idx <= byte_idx + 16'd1;
                            end
                        end else begin
                            if (last_total) begin
                                all_done <= 1'b1;              // 等末拍被接收
                            end else begin
                                byte_idx <= byte_idx + 16'd1;
                            end
                        end
                    end
                end
            endcase
        end
    end

    crc32_stream u_crc (
        .clk   (clk),
        .rst   (rst),
        .init  (crc_init),
        .valid (crc_valid),
        .data  (crc_byte),
        .crc   (crc_now)
    );

endmodule

`default_nettype wire
