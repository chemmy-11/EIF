// =============================================================================
// tb_aurora_chan.v — Aurora 64B/66B 用户数据面模型（单向）
// -----------------------------------------------------------------------------
// 真链路的两条硬性质，本模型必须照做，否则仿真就是在测一个不存在的东西：
//   1. **接收侧没有 ready**：Aurora 的 m_axi_rx_* 不提供反压，接收端每拍都得吞。
//      所以本模型的 m_* 侧只有 tvalid，没有 tready。
//   2. **发送侧有 tready**：s_axi_tx_tready 会随链路状态变化，源端必须能停。
//      本模型用 tready 实现「TX ready 停顿」和「光突发」。
//
// 误差注入：为了让「位翻转 → CRC 错 → 整条记录丢弃」这条路径可测，模型只在
//   **DATA 记录的第 2/3 拍（负载区）** 翻 1 bit —— 翻在头上会把长度字段打坏，
//   记录边界就找不回来了，那测的是另一件事（重同步）而不是 CRC 判据。
//   记录类型从每条记录首拍的 byte3 取（契约 §1：offset 3 = type）。
// =============================================================================
module tb_aurora_chan (
    input  wire        clk,
    input  wire        rst,

    // ---- 上游（record_tx）----
    input  wire [63:0] s_tdata,
    input  wire        s_tlast,
    input  wire [7:0]  s_tkeep,
    input  wire        s_tvalid,
    output wire        s_tready,

    // ---- 下游（record_rx，无反压）----
    output reg  [63:0] m_tdata,
    output reg         m_tlast,
    output reg  [7:0]  m_tkeep,
    output reg         m_tvalid,

    input  wire [1:0]  tmode,        // 0 = 常通；1 = 随机停顿；2 = 长突发停顿
    input  wire        force_stall,  // 1 = 光中断（长时间停）
    input  wire        err_req,      // 电平：请求在下一条 DATA 记录的负载拍上翻位
    output reg         err_ack,      // 单拍：已注入
    input  wire [31:0] seed
);

    // ---- 停顿生成 ----
    reg [15:0] lfsr;
    always @(posedge clk) begin
        if (rst) lfsr <= (seed[15:0] == 16'd0) ? 16'hACE1 : seed[15:0];
        else     lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
    end

    reg stall_r;
    always @(*) begin
        case (tmode)
            2'd1:    stall_r = (lfsr[3:0] < 4'd3);      // 约 19% 的拍停
            2'd2:    stall_r = (lfsr[6:0] < 7'd70);     // 长停 + 长通
            default: stall_r = 1'b0;
        endcase
    end
    assign s_tready = ~(stall_r | force_stall);

    // ---- 记录内拍计数与类型（用于把误码只打到 DATA 负载上）----
    reg [7:0] wcnt;
    reg [7:0] cur_type;
    reg       err_pending, err_fired;

    wire accept = s_tvalid && s_tready;

    // ---- 2 级流水转发 ----
    reg [63:0] p1_data;
    reg        p1_last, p1_v;
    reg [7:0]  p1_keep;

    always @(posedge clk) begin
        if (rst) begin
            p1_v <= 1'b0; p1_last <= 1'b0; p1_keep <= 8'd0; p1_data <= 64'd0;
            m_tvalid <= 1'b0; m_tlast <= 1'b0; m_tkeep <= 8'd0; m_tdata <= 64'd0;
            wcnt <= 8'd0; cur_type <= 8'd0;
            err_pending <= 1'b0; err_fired <= 1'b0; err_ack <= 1'b0;
        end else begin
            err_ack <= 1'b0;

            if (err_req && !err_pending && !err_fired) err_pending <= 1'b1;

            p1_v <= 1'b0;
            if (accept) begin
                p1_data <= s_tdata;
                p1_last <= s_tlast;
                p1_keep <= s_tkeep;
                p1_v    <= 1'b1;
                if (wcnt == 8'd0) cur_type <= s_tdata[31:24];   // byte3 = type
            end

            m_tvalid <= p1_v;
            m_tdata  <= p1_data;
            m_tlast  <= p1_last;
            m_tkeep  <= p1_keep;

            // 误码注入：只打 DATA（type=0）记录的第 2/3 拍
            if (p1_v && err_pending && !err_fired &&
                (cur_type == 8'h00) && (wcnt >= 8'd2) && (wcnt <= 8'd3)) begin
                m_tdata  <= p1_data ^ 64'h0000_0000_0002_0000;
                err_fired <= 1'b1;
                err_ack   <= 1'b1;
            end

            if (accept) begin
                if (s_tlast) wcnt <= 8'd0;
                else         wcnt <= wcnt + 8'd1;
            end
        end
    end

endmodule
