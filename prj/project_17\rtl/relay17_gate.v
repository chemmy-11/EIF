// =============================================================================
// relay17_gate.v -- G2 TxGate：本地授权、毫秒→本地 tick 换算、倒计时与启动许可
// -----------------------------------------------------------------------------
// 位置：user_clk_b（SFPB 发送域）。
// 任务书 §2「G2 与两种执行方式」：
//   许可范围仅为「新帧启动」：本地核任务授权 ∧ 帧完整（描述符已发布）∧
//   发送器空闲 ∧ remain_ticks >= frame_budget_ticks + guard_ticks。
//   已起帧不因窗口耗尽而中断（由 relay17_ddr_rd / 输出流保持握手）；若已起帧
//   越窗，发完并计 violation（该试次判无效）。
// 单位：OPEN 由控制面给毫秒，**在应用沿**按本域 CLK_HZ 向上换算成 tick（任务书
//   §2 控制：PL 在应用沿把毫秒换算成本地时钟 tick 并核溢出）。
// 许可握手：start_permit 是单周期脉冲（送 xpm_cdc_handshake 的 src_send），
//   读引擎消费后回 permit_ack，期间 permit_pending 阻止重复发许可。
// =============================================================================
`timescale 1ns / 1ps

module relay17_gate #(
    parameter integer CLK_HZ = 156250000     // 本域时钟频率（Hz）
) (
    input  wire        clk,
    input  wire        rstn,

    // ---- 控制面提交脉冲（已跨域到本域，单周期）----
    input  wire        cfg_open_pulse,
    input  wire [31:0] cfg_open_ms,
    input  wire [31:0] cfg_budget_ticks,
    input  wire [31:0] cfg_guard_ticks,
    input  wire        cfg_close_pulse,
    input  wire        cfg_reset_pulse,
    input  wire        cfg_clear_pulse,

    // ---- 数据面握手 ----
    input  wire        frame_ready,     // 描述符可用（帧完整）
    input  wire        tx_idle,         // SFPB 发送器空闲且输出 FIFO 空
    input  wire        frame_in_flight, // 已起帧未发完（TX 域观测）
    output reg         start_permit,    // 单周期：允许读引擎启动一个新帧
    input  wire        permit_ack,      // 读引擎已消费许可（跨域回来）

    // ---- APPLIED 回执（粘滞，控制面读后清除）----
    output reg  [31:0] applied_tick,
    output reg         applied_valid,
    output reg  [31:0] cnt_applied,

    // ---- 状态与计数 ----
    output reg         gate_active,
    output reg  [31:0] remain_ticks,
    output reg  [31:0] tick_now,
    output reg  [31:0] cnt_open,
    output reg  [31:0] cnt_close,
    output reg  [31:0] cnt_violation,
    output reg  [31:0] cnt_reject_budget,
    output wire [31:0] clock_hz
);

    localparam [63:0] TICKS_PER_MS = CLK_HZ / 1000;

    assign clock_hz = CLK_HZ[31:0];

    // ---------------------------------------------------------------------
    // 自由计数 tick（32 bit，约 27 s @156.25 MHz 回绕——够单次开窗）
    // ---------------------------------------------------------------------
    always @(posedge clk) begin
        if (!rstn) tick_now <= 32'd0;
        else       tick_now <= tick_now + 32'd1;
    end

    // ---------------------------------------------------------------------
    // 毫秒 → tick（64 bit 乘法，溢出钳到 0xFFFFFFFF）
    // ---------------------------------------------------------------------
    reg  [63:0] open_ticks64;
    always @* begin
        open_ticks64 = {32'd0, cfg_open_ms} * TICKS_PER_MS;
    end
    wire [31:0] open_ticks = (open_ticks64 > 64'h0000_0000_FFFF_FFFF)
                             ? 32'hFFFF_FFFF : open_ticks64[31:0];

    wire [32:0] budget_plus_guard = {1'b0, cfg_budget_ticks} + {1'b0, cfg_guard_ticks};
    wire        window_sufficient = ({1'b0, remain_ticks} >= budget_plus_guard);

    // 许可待确认：一次只允许一个未完成的四相握手
    reg  permit_pending;

    // 预算不足计数：只在"门开、帧就绪、发送器空闲、窗口不够"的上升沿计一次
    reg  reject_d;
    wire reject_now = gate_active && frame_ready && tx_idle && !frame_in_flight &&
                      !window_sufficient;

    // 四相握手（XPM_CDC_HANDSHAKE 的 src_send 必须是电平，保持到 src_rcv）：
    //   置位：门开 + 帧就绪 + 发送器空闲 + 无在途帧 + 窗口够 + 当前无未完成握手
    //   撤销：看到 permit_ack；撤销后 permit_ack 还要若干拍才落回 0，
    //         permit_busy 含 ack 电平，因此不会在这段里重新置位。
    wire permit_busy = start_permit | permit_ack;
    wire permit_want = gate_active && frame_ready && tx_idle && !frame_in_flight &&
                       window_sufficient && !permit_busy;

    always @(posedge clk) begin
        if (!rstn) begin
            gate_active       <= 1'b0;
            remain_ticks      <= 32'd0;
            applied_tick      <= 32'd0;
            applied_valid     <= 1'b0;
            cnt_applied       <= 32'd0;
            cnt_open          <= 32'd0;
            cnt_close         <= 32'd0;
            cnt_violation     <= 32'd0;
            cnt_reject_budget <= 32'd0;
            start_permit      <= 1'b0;
            permit_pending    <= 1'b0;
            reject_d          <= 1'b0;
        end else begin
            // 许可回执：读引擎消费后（src_rcv 拉高）撤请求；
            // XPM 四相握手要求 src_send 是电平并保持到 src_rcv，
            // 原先的"单拍脉冲 + pending"会让第二次握手叠在第一次的尾部，
            // 表现为 send=2/src_rcv=1、后续请求再也拿不到确认（PC1 2026-12-12 复现）。
            if (permit_ack) start_permit <= 1'b0;

            if (cfg_reset_pulse) begin
                // RESET_RUN：关闭门、清倒计时与 APPLIED；历史计数保留供审计
                gate_active   <= 1'b0;
                remain_ticks  <= 32'd0;
                applied_valid <= 1'b0;
            end else if (cfg_clear_pulse) begin
                cnt_applied       <= 32'd0;
                cnt_open          <= 32'd0;
                cnt_close         <= 32'd0;
                cnt_violation     <= 32'd0;
                cnt_reject_budget <= 32'd0;
            end else begin
                // ---- 开门（毫秒在应用沿换算；0 ms 不接受）----
                if (cfg_open_pulse && !gate_active && (cfg_open_ms != 32'd0) &&
                    (open_ticks != 32'd0)) begin
                    gate_active   <= 1'b1;
                    remain_ticks  <= open_ticks;
                    applied_tick  <= tick_now;
                    applied_valid <= 1'b1;
                    cnt_applied   <= cnt_applied + 32'd1;
                    cnt_open      <= cnt_open + 32'd1;
                end
                // ---- 关门 ----
                if (cfg_close_pulse) begin
                    gate_active  <= 1'b0;
                    remain_ticks <= 32'd0;
                    cnt_close    <= cnt_close + 32'd1;
                end
                // ---- 倒计时 ----
                if (gate_active && !cfg_open_pulse && !cfg_close_pulse) begin
                    if (remain_ticks != 32'd0) begin
                        remain_ticks <= remain_ticks - 32'd1;
                        // 窗口耗尽那一拍仍有在途帧 ⇒ 越窗违约（试次判无效）
                        if ((remain_ticks == 32'd1) && frame_in_flight) begin
                            cnt_violation <= cnt_violation + 32'd1;
                        end
                    end else begin
                        gate_active <= 1'b0;
                    end
                end
                // ---- 许可：四相电平握手，逐帧放行 ----
                // permit_busy 覆盖"请求已置位"与"确认仍为高"两段，
                // 保证一次开门期间可以连续放行，又不会把两次握手叠在一起。
                if (permit_want) start_permit <= 1'b1;
                permit_pending <= (start_permit | permit_ack);
                // ---- 末窗预算不足（每帧只计一次）----
                if (reject_now && !reject_d) begin
                    cnt_reject_budget <= cnt_reject_budget + 32'd1;
                end
                reject_d <= reject_now;
            end
        end
    end

endmodule
