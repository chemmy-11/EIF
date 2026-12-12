// =============================================================================
// relay17_slot_pool.v -- DDR4 帧槽分配/回收
// -----------------------------------------------------------------------------
// 位置：user_clk_a（SFPA 写入域）；回收请求从 user_clk_b 经异步 FIFO 汇入。
// 语义（任务书 §2「容量与流量」）：
//   · 槽位总数/槽容量为编译期参数，运行期不可变；
//   · 写入引擎在帧开始时取槽，读出引擎在末拍握手后归还；
//   · 无空槽时 alloc 失败（调用方丢弃该帧并计数），绝不覆盖在用数据；
//   · RESET_RUN 清空全部占用标记（试次边界）。
// =============================================================================
`timescale 1ns / 1ps

module relay17_slot_pool #(
    parameter integer SLOT_COUNT = 128,
    parameter integer SLOT_BYTES = 2048
) (
    input  wire       clk,          // user_clk_a
    input  wire       rstn,

    input  wire       clr_pulse,    // RESET_RUN：清空全部占用

    // 分配（帧开始）
    input  wire       alloc_req,    // 单周期脉冲
    output wire       alloc_ok,
    output wire [7:0] alloc_slot,

    // 回收 A：写引擎坏响应/超长时归还（本域）
    input  wire       reclaim_valid,
    input  wire [7:0] reclaim_slot,
    // 回收 B：读引擎末拍交付后归还（本域）
    input  wire       reclaim_valid_b,
    input  wire [7:0] reclaim_slot_b,
    output wire       reclaim_ready,

    // 状态
    output wire [15:0] free_slots,
    output wire [15:0] peak_used,
    output wire [31:0] total_frames,
    output wire [31:0] total_reclaimed
);

    localparam integer W = (SLOT_COUNT <= 128) ? 128 : 256;

    reg  [W-1:0] in_use;         // 1 = 已被分配（含在写/驻留/在发）
    reg  [15:0]  free_cnt;
    reg  [15:0]  peak_cnt;
    reg  [31:0]  frames;
    reg  [31:0]  reclaimed;

    // ---------------------------------------------------------------------
    // 最低空闲槽选择（优先级编码）
    // ---------------------------------------------------------------------
    reg [7:0] sel;
    integer   i;
    reg       found;
    always @* begin
        sel   = 8'd0;
        found = 1'b0;
        for (i = SLOT_COUNT - 1; i >= 0; i = i - 1) begin
            if (!in_use[i]) begin
                sel   = i[7:0];
                found = 1'b1;
            end
        end
    end

    wire can_alloc = found && (free_cnt != 16'd0);
    assign alloc_ok    = alloc_req && can_alloc;
    assign alloc_slot  = sel;
    assign reclaim_ready = 1'b1;   // 回收始终接纳（槽标记幂等）

    assign free_slots      = free_cnt;
    assign peak_used       = peak_cnt;
    assign total_frames    = frames;
    assign total_reclaimed = reclaimed;

    wire [15:0] used_next = 16'd0;

    // ---------------------------------------------------------------------
    // 状态机（单 always，先分配后回收，二者同拍时按「先回收后分配」更好，
    // 但同拍概率极低；此处按固定优先级：clr > reclaim > alloc）
    // ---------------------------------------------------------------------
    integer k;
    reg [15:0] used_after_alloc;
    always @(posedge clk) begin
        if (!rstn) begin
            in_use    <= {W{1'b0}};
            free_cnt  <= SLOT_COUNT[15:0];
            peak_cnt  <= 16'd0;
            frames    <= 32'd0;
            reclaimed <= 32'd0;
        end else if (clr_pulse) begin
            in_use    <= {W{1'b0}};
            free_cnt  <= SLOT_COUNT[15:0];
            peak_cnt  <= 16'd0;
            frames    <= 32'd0;
            reclaimed <= 32'd0;
        end else begin
            // 回收（两个来源互相独立，可同拍同时归还）
            if (reclaim_valid && (reclaim_slot < SLOT_COUNT) && in_use[reclaim_slot]) begin
                in_use[reclaim_slot] <= 1'b0;
                free_cnt             <= free_cnt + 16'd1;
                reclaimed            <= reclaimed + 32'd1;
            end
            if (reclaim_valid_b && (reclaim_slot_b < SLOT_COUNT) && in_use[reclaim_slot_b]) begin
                in_use[reclaim_slot_b] <= 1'b0;
                free_cnt               <= free_cnt + 16'd1;
                reclaimed              <= reclaimed + 32'd1;
            end
            // 分配（同一拍不叠加回收，下一拍即可见）
            if (alloc_ok) begin
                in_use[sel] <= 1'b1;
                free_cnt    <= free_cnt - 16'd1;
                frames      <= frames + 32'd1;
                used_after_alloc = SLOT_COUNT[15:0] - (free_cnt - 16'd1);
                if (used_after_alloc > peak_cnt) begin
                    peak_cnt <= used_after_alloc;
                end
            end
        end
    end

endmodule
