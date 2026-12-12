// =============================================================================
// relay17_ctrl_axil.v -- prj17 控制面 AXI4-Lite 从机（MicroBlaze M_AXI_DP 侧）
// -----------------------------------------------------------------------------
// 域：clk_100m（BD 的 clk_100m 输入）。MicroBlaze 只做配置/命令校验/读回；
// 计时、门控、搬运全部在 PL 各自的时钟域（任务书 §2 控制）。
//
// 设计要点：
//  · 多位配置走 **shadow → commit**：写 0x008~0x01C 只改影子；CTRL 的
//    ARM_COMMIT / OPEN_COMMIT 位把影子原子提交，并产生单周期提交脉冲。
//  · APPLIED 由应用侧（gate 域）回填，本模块只保存并供读回。
//  · 事件 FIFO：PL 产生，16 条 × 64 bit，AXI 侧逐条弹出（READ_EVENTS 用）。
//  · 状态输入全部假定已被跨域同步到 clk_100m（由 relay17_stat_bridge 完成）。
// =============================================================================
`timescale 1ns / 1ps

module relay17_ctrl_axil #(
    parameter [15:0] SLOT_COUNT = 16'd128,
    parameter [15:0] SLOT_BYTES = 16'd2048,
    // 出口（OUT）队列：SFPC RX -> GE1 TX 的流式通路，FIFO 1024 x 8 B，
    // 同时在途只允许一帧（流式，不驻留）
    parameter [15:0] OUT_FIFO_BYTES = 16'd8192
) (
    input  wire        aclk,
    input  wire        aresetn,

    // ---- AXI4-Lite 从机 ----
    input  wire [11:0] s_axi_awaddr,
    input  wire        s_axi_awvalid,
    output reg         s_axi_awready,
    input  wire [31:0] s_axi_wdata,
    input  wire [3:0]  s_axi_wstrb,
    input  wire        s_axi_wvalid,
    output reg         s_axi_wready,
    output reg  [1:0]  s_axi_bresp,
    output reg         s_axi_bvalid,
    input  wire        s_axi_bready,
    input  wire [11:0] s_axi_araddr,
    input  wire        s_axi_arvalid,
    output reg         s_axi_arready,
    output reg  [31:0] s_axi_rdata,
    output reg  [1:0]  s_axi_rresp,
    output reg         s_axi_rvalid,
    input  wire        s_axi_rready,

    // ---- 配置输出（clk_100m 域；对端再用 shadow/commit 跨域）----
    output reg  [31:0] cfg_open_ms,
    output reg  [31:0] cfg_budget_ticks,
    output reg  [31:0] cfg_guard_ticks,
    output reg  [15:0] cfg_run_id,
    output reg  [15:0] cfg_txn_id,
    output reg  [1:0]  cfg_policy,
    output reg  [11:0] cfg_data_frames,
    output reg  [31:0] cfg_arm_bytes,
    output reg  [31:0] cfg_cmd_id,
    output reg         cfg_scope,
    output reg         cfg_arm_pulse,
    output reg         cfg_open_pulse,
    output reg         cfg_close_pulse,
    output reg         cfg_reset_pulse,
    output reg         cfg_clear_pulse,

    // ---- 状态输入（已同步到本域）----
    input  wire        st_ddr_ready,
    input  wire        st_link_a,
    input  wire        st_link_b,
    input  wire        st_link_c,
    input  wire        st_gate_active,
    input  wire [31:0] st_remain_ticks,
    input  wire [31:0] st_tick_now,
    input  wire [31:0] st_applied_tick,
    input  wire        st_applied_valid,
    input  wire [31:0] st_clock_hz,
    input  wire [15:0] st_free_slots,
    input  wire [15:0] st_peak_used,
    input  wire [31:0] st_gate_open,
    input  wire [31:0] st_gate_close,
    input  wire [31:0] st_gate_violation,
    input  wire [31:0] st_gate_reject,
    input  wire [31:0] st_wr_frames,
    input  wire [31:0] st_rd_frames,
    input  wire [31:0] st_drops,
    input  wire [31:0] st_bresp_err,
    input  wire [31:0] st_ddr_bytes,
    input  wire [31:0] st_out_frames,

    // ---- 事件注入（来自 PL 各域，已同步为单周期脉冲）----
    input  wire        evt_push,
    input  wire [7:0]  evt_type,
    input  wire [23:0] evt_param,
    input  wire [31:0] evt_tick,

    // ---- 对外观测量（VIO 用）----
    output wire [31:0] dbg_status0,
    output wire [31:0] dbg_status1
);

    // ------------------------------------------------------------------
    // 影子寄存器
    // ------------------------------------------------------------------
    reg [31:0] sh_run_id_txn;   // [15:0] run_id, [17:16] policy, [31:20] frames
    reg [31:0] sh_arm_bytes;
    reg [31:0] sh_open_ms;
    reg        sh_scope;
    reg [31:0] sh_cmd_id;
    reg [31:0] sh_txn_id;

    // ------------------------------------------------------------------
    // 握手：先收 AW/W，再一起处理（AXI4-Lite 允许各自独立握手）
    // ------------------------------------------------------------------
    reg        aw_have;
    reg [11:0] aw_addr_r;
    reg        w_have;
    reg [31:0] w_data_r;

    wire wr_fire = aw_have && w_have;

    // 读通道
    reg [11:0] ar_addr_r;

    // 地址解码
    localparam [11:0] A_ID        = 12'h000;
    localparam [11:0] A_CTRL      = 12'h004;
    localparam [11:0] A_RUN_TXN   = 12'h008;
    localparam [11:0] A_ARM_BYTES = 12'h00C;
    localparam [11:0] A_OPEN_MS   = 12'h010;
    localparam [11:0] A_SCOPE     = 12'h014;
    localparam [11:0] A_BUDGET    = 12'h018;
    localparam [11:0] A_GUARD     = 12'h01C;
    localparam [11:0] A_CAP       = 12'h020;
    localparam [11:0] A_CMD_ID    = 12'h024;
    localparam [11:0] A_TXN_ID    = 12'h028;
    localparam [11:0] A_STATUS0   = 12'h030;
    localparam [11:0] A_FREE      = 12'h034;
    localparam [11:0] A_PEAK      = 12'h038;
    localparam [11:0] A_CLOCK_HZ  = 12'h03C;
    localparam [11:0] A_APPL_TICK = 12'h040;
    localparam [11:0] A_APPL_FLAG = 12'h044;
    localparam [11:0] A_GATE_CNT  = 12'h048;
    localparam [11:0] A_GATE_CNT2 = 12'h04C;
    localparam [11:0] A_WR_FRAMES = 12'h050;
    localparam [11:0] A_RD_FRAMES = 12'h054;
    localparam [11:0] A_DROPS     = 12'h058;
    localparam [11:0] A_BRESP     = 12'h05C;
    localparam [11:0] A_DDR_BYTES = 12'h060;
    localparam [11:0] A_REMAIN    = 12'h064;
    localparam [11:0] A_TICK_NOW  = 12'h068;
    localparam [11:0] A_EVT_DATA  = 12'h070;
    localparam [11:0] A_EVT_CTRL  = 12'h074;
    // 出口（OUT 队列）容量与计数：B 侧特有，STATUS OUT 读这两只
    localparam [11:0] A_OUT_CAP   = 12'h080;
    localparam [11:0] A_OUT_CNT   = 12'h084;

    // ------------------------------------------------------------------
    // 事件 FIFO（16 × 64 bit）
    // ------------------------------------------------------------------
    reg [63:0] evt_mem [0:15];
    reg [4:0]  evt_wr, evt_rd;
    wire [4:0] evt_cnt = evt_wr - evt_rd;

    // 读数据组合
    reg [31:0] rd_mux;
    always @* begin
        case (ar_addr_r)
        A_ID:        rd_mux = 32'h5A17_0017;
        A_CTRL:      rd_mux = 32'd0;
        A_RUN_TXN:   rd_mux = sh_run_id_txn;
        A_ARM_BYTES: rd_mux = sh_arm_bytes;
        A_OPEN_MS:   rd_mux = sh_open_ms;
        A_SCOPE:     rd_mux = {31'd0, sh_scope};
        A_BUDGET:    rd_mux = cfg_budget_ticks;
        A_GUARD:     rd_mux = cfg_guard_ticks;
        A_CAP:       rd_mux = {SLOT_BYTES, SLOT_COUNT};
        A_CMD_ID:    rd_mux = sh_cmd_id;
        A_TXN_ID:    rd_mux = {16'd0, sh_txn_id[15:0]};
        A_STATUS0:   rd_mux = {{(32-8){1'b0}}, st_gate_active, st_link_c, st_link_b,
                               st_link_a, 1'b0, st_ddr_ready, 1'b0, 1'b0};
        A_FREE:      rd_mux = {16'd0, st_free_slots};
        A_PEAK:      rd_mux = {16'd0, st_peak_used};
        A_CLOCK_HZ:  rd_mux = st_clock_hz;
        A_APPL_TICK: rd_mux = st_applied_tick;
        A_APPL_FLAG: rd_mux = {31'd0, st_applied_valid};
        A_GATE_CNT:  rd_mux = {st_gate_open[15:0], st_gate_close[15:0]};
        A_GATE_CNT2: rd_mux = {st_gate_violation[15:0], st_gate_reject[15:0]};
        A_WR_FRAMES: rd_mux = st_wr_frames;
        A_RD_FRAMES: rd_mux = st_rd_frames;
        A_DROPS:     rd_mux = st_drops;
        A_BRESP:     rd_mux = st_bresp_err;
        A_DDR_BYTES: rd_mux = st_ddr_bytes;
        A_REMAIN:    rd_mux = st_remain_ticks;
        A_OUT_CAP:   rd_mux = {OUT_FIFO_BYTES, 16'd1};   // 出口：FIFO 字节数 + 同时在途帧数
        A_OUT_CNT:   rd_mux = st_out_frames;
        A_TICK_NOW:  rd_mux = st_tick_now;
        A_EVT_DATA:  rd_mux = evt_mem[evt_rd[3:0]][31:0];
        A_EVT_CTRL:  rd_mux = {{(32-7){1'b0}}, 1'b0, evt_cnt[4:0], 1'b0};
        default:     rd_mux = 32'hDEAD_BEEF;
        endcase
    end

    assign dbg_status0 = {{(32-8){1'b0}}, st_gate_active, st_link_c, st_link_b,
                          st_link_a, 1'b0, st_ddr_ready, 1'b0, 1'b0};
    assign dbg_status1 = {16'd0, st_free_slots};

    // ------------------------------------------------------------------
    // 总线 + 寄存器
    // ------------------------------------------------------------------
    always @(posedge aclk) begin
        if (!aresetn) begin
            s_axi_awready  <= 1'b0;
            s_axi_wready   <= 1'b0;
            s_axi_bvalid   <= 1'b0;
            s_axi_bresp    <= 2'b00;
            s_axi_arready  <= 1'b0;
            s_axi_rvalid   <= 1'b0;
            s_axi_rresp    <= 2'b00;
            s_axi_rdata    <= 32'd0;
            aw_have        <= 1'b0;
            w_have         <= 1'b0;
            aw_addr_r      <= 12'd0;
            w_data_r       <= 32'd0;
            ar_addr_r      <= 12'd0;
            sh_run_id_txn  <= 32'd0;
            sh_arm_bytes   <= 32'd0;
            sh_open_ms     <= 32'd0;
            sh_scope       <= 1'b0;
            sh_cmd_id      <= 32'd0;
            sh_txn_id      <= 32'd0;
            cfg_open_ms    <= 32'd1;
            cfg_budget_ticks <= 32'd4096;
            cfg_guard_ticks  <= 32'd1024;
            cfg_run_id     <= 16'd0;
            cfg_txn_id     <= 16'd0;
            cfg_policy     <= 2'd0;
            cfg_data_frames<= 12'd0;
            cfg_arm_bytes  <= 32'd0;
            cfg_cmd_id     <= 32'd0;
            cfg_scope      <= 1'b0;
            cfg_arm_pulse  <= 1'b0;
            cfg_open_pulse <= 1'b0;
            cfg_close_pulse<= 1'b0;
            cfg_reset_pulse<= 1'b0;
            cfg_clear_pulse<= 1'b0;
            evt_wr         <= 5'd0;
            evt_rd         <= 5'd0;
        end else begin
            // ---- 默认撤脉冲 ----
            cfg_arm_pulse   <= 1'b0;
            cfg_open_pulse  <= 1'b0;
            cfg_close_pulse <= 1'b0;
            cfg_reset_pulse <= 1'b0;
            cfg_clear_pulse <= 1'b0;

            // ---- 写通道 ----
            s_axi_awready <= !aw_have;
            s_axi_wready  <= !w_have;
            if (s_axi_awvalid && !aw_have) begin
                aw_have   <= 1'b1;
                aw_addr_r <= s_axi_awaddr;
            end
            if (s_axi_wvalid && !w_have) begin
                w_have   <= 1'b1;
                w_data_r <= s_axi_wdata;
            end

            if (wr_fire) begin
                case (aw_addr_r)
                A_CTRL: begin
                    cfg_arm_pulse   <= w_data_r[1];
                    cfg_open_pulse  <= w_data_r[2];
                    cfg_close_pulse <= w_data_r[3];
                    cfg_reset_pulse <= w_data_r[0];
                    cfg_clear_pulse <= w_data_r[4];
                    if (w_data_r[1]) begin
                        // ARM_COMMIT：影子原子提交到 gate/描述符侧
                        cfg_run_id      <= sh_run_id_txn[15:0];
                        cfg_policy      <= sh_run_id_txn[17:16];
                        cfg_data_frames <= sh_run_id_txn[31:20];
                        cfg_txn_id      <= sh_txn_id[15:0];
                        cfg_arm_bytes   <= sh_arm_bytes;
                    end
                    if (w_data_r[2]) begin
                        cfg_open_ms <= sh_open_ms;
                        cfg_scope   <= sh_scope;
                    end
                end
                A_RUN_TXN:   sh_run_id_txn <= w_data_r;
                A_ARM_BYTES: sh_arm_bytes  <= w_data_r;
                A_OPEN_MS:   sh_open_ms    <= w_data_r;
                A_SCOPE:     sh_scope      <= w_data_r[0];
                A_BUDGET:    cfg_budget_ticks <= w_data_r;
                A_GUARD:     cfg_guard_ticks  <= w_data_r;
                A_CMD_ID: begin
                    sh_cmd_id  <= w_data_r;
                    cfg_cmd_id <= w_data_r;
                end
                A_TXN_ID:    sh_txn_id     <= w_data_r;
                A_EVT_CTRL: begin
                    // bit0 写 1：弹出一条事件
                    if (w_data_r[0] && (evt_cnt != 5'd0)) begin
                        evt_rd <= evt_rd + 5'd1;
                    end
                end
                default: ;
                endcase
                s_axi_bvalid <= 1'b1;
                s_axi_bresp  <= 2'b00;
                aw_have      <= 1'b0;
                w_have       <= 1'b0;
            end
            if (s_axi_bvalid && s_axi_bready) s_axi_bvalid <= 1'b0;

            // ---- 读通道 ----
            s_axi_arready <= !s_axi_rvalid;
            if (s_axi_arvalid && !s_axi_rvalid) begin
                ar_addr_r   <= s_axi_araddr;
                s_axi_rdata <= rd_mux;
                s_axi_rvalid<= 1'b1;
                s_axi_rresp <= 2'b00;
            end
            if (s_axi_rvalid && s_axi_rready) s_axi_rvalid <= 1'b0;

            // ---- 事件写入（PL 侧单周期脉冲；满则丢弃并保持计数不丢）----
            if (evt_push && (evt_cnt != 5'd16)) begin
                evt_mem[evt_wr[3:0]] <= {evt_tick[31:0], evt_type, evt_param[23:0]};
                evt_wr <= evt_wr + 5'd1;
            end
        end
    end

endmodule
