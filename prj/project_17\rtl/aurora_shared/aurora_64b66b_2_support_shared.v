//=============================================================================
// aurora_64b66b_2_support_shared.v — prj15 v2.0 中继板 B 第三核（SFPC = GT X1Y10）
//
// 派生自 prj13 D-fix 的 rtl/shared_logic/aurora_64b66b_1_support_shared.v
// （cbfd3045），**只做三件事**：模块名 +1、内部 _b 后缀改 _c、裸核换成
// aurora_64b66b_2（由 ip/aurora_64b66b_2/aurora_64b66b_2.xci 生成，C_START_LANE=X1Y10）。
// 参考时钟与 QPLL 四件套仍全部来自同 quad 兄弟实例 aurora_64b66b_0_support_ext
// —— 一个 quad 只允许一个 GT_COMMON（PITFALLS #6）。
//=============================================================================
`timescale 1 ns / 10 ps
(* DowngradeIPIdentifiedWarnings="yes" *)
module aurora_64b66b_2_support_shared (
    // TX AXI4-S（echo FIFO → B 核发送）
    input  [63:0]   s_axi_tx_tdata,
    input  [7:0]    s_axi_tx_tkeep,
    input           s_axi_tx_tlast,
    input           s_axi_tx_tvalid,
    output          s_axi_tx_tready,
    // RX AXI4-S（B 核接收 → echo FIFO）
    output [63:0]   m_axi_rx_tdata,
    output [7:0]    m_axi_rx_tkeep,
    output          m_axi_rx_tlast,
    output          m_axi_rx_tvalid,
    // GT 串行 IO（光口Y9）
    input           rxp,
    input           rxn,
    output          txp,
    output          txn,
    // 错误/状态
    output          hard_err,
    output          soft_err,
    output          channel_up,
    output          lane_up,
    // 系统
    output          user_clk_out,
    output          sync_clk_out,
    input           reset_pb,
    input   [2:0]   loopback,
    input           pma_init,
    input           init_clk,
    output          gt_pll_lock,
    // ---- 共享资源（来自 aurora_64b66b_0_support_ext）----
    input           refclk1_shared,           // MGTREFCLK1(156.25M, T6/T5) 缓冲后
    input           gt_qpllclk_shared,        // QPLL 时钟
    input           gt_qpllrefclk_shared,     // QPLL 参考时钟
    input           gt_qplllock_shared,       // QPLL 锁定
    input           gt_qpllrefclklost_shared, // QPLL 参考丢失
    output          gt_to_common_qpllreset_out // 本核 QPLL 复位请求(送到 _ext OR)
);
//---- 内部连线 ----
    wire          user_clk_c, sync_clk_c;
    wire          mmcm_not_locked_c;
    wire          bufg_gt_clr_c;
    wire          tx_out_clk_c;
    wire          sysreset_from_support_c;
    wire          pma_init_c;
    wire [31:0]   drp_rdata_c;
    wire          drp_awready_c, drp_wready_c, drp_bvalid_c, drp_arready_c, drp_rvalid_c;
    wire [1:0]    drp_bresp_c, drp_rresp_c;
    wire          link_reset_c, sys_reset_c;
    // 注意: 核的 gt_pll_lock 是状态输出口(由核驱动, 供上层观测); 外部锁定状态走 gt_qplllock_quad1_in
//---- bufg_gt_clr 延时（与 _support 同款）----
    localparam DLY_FACTOR = 16;
    reg                     bufg_gt_clr_delayed = 1'b1;
    reg [DLY_FACTOR-1:0]    bufg_gt_clr_dly_cnt  = 'h0;
    always @(posedge init_clk or posedge bufg_gt_clr_c) begin
        if (bufg_gt_clr_c) begin
            bufg_gt_clr_delayed <= 1'b1;
            bufg_gt_clr_dly_cnt <= 'h0;
        end else begin
            bufg_gt_clr_dly_cnt <= bufg_gt_clr_dly_cnt + 1;
            if (&bufg_gt_clr_dly_cnt)
                bufg_gt_clr_delayed <= 1'b0;
        end
    end
//---- 时钟模块（每实例私有 MMCM：tx_out_clk → user_clk/sync_clk）----
    aurora_64b66b_0_CLOCK_MODULE clock_module_i (
        .CLK              (tx_out_clk_c),          // 来自 B 核 GT txoutclk
        .CLK_LOCKED       (bufg_gt_clr_delayed),
        .USER_CLK         (user_clk_c),
        .SYNC_CLK         (sync_clk_c),
        .MMCM_NOT_LOCKED  (mmcm_not_locked_c)
    );
    assign user_clk_out = user_clk_c;
    assign sync_clk_out = sync_clk_c;
//---- 复位逻辑（每实例私有）----
    aurora_64b66b_0_SUPPORT_RESET_LOGIC support_reset_logic_i (
        .RESET         (reset_pb),
        .USER_CLK      (user_clk_c),
        .INIT_CLK      (init_clk),
        .GT_RESET_IN   (pma_init),
        .SYSTEM_RESET  (sysreset_from_support_c),
        .GT_RESET_OUT  (pma_init_c)
    );
//---- B 裸核（GT X1Y9；QPLL/refclk 来自共享输入；DRP 悬空同 A）----
    aurora_64b66b_2  aurora_64b66b_2_i (
        // TX AXI4-S
        .s_axi_tx_tdata  (s_axi_tx_tdata),
        .s_axi_tx_tlast  (s_axi_tx_tlast),
        .s_axi_tx_tkeep  (s_axi_tx_tkeep),
        .s_axi_tx_tvalid (s_axi_tx_tvalid),
        .s_axi_tx_tready (s_axi_tx_tready),
        // RX AXI4-S
        .m_axi_rx_tdata  (m_axi_rx_tdata),
        .m_axi_rx_tlast  (m_axi_rx_tlast),
        .m_axi_rx_tkeep  (m_axi_rx_tkeep),
        .m_axi_rx_tvalid (m_axi_rx_tvalid),
        // GT 串行 IO
        .rxp             (rxp),
        .rxn             (rxn),
        .txp             (txp),
        .txn             (txn),
        // 参考时钟（共享）
        .refclk1_in      (refclk1_shared),
        .hard_err        (hard_err),
        .soft_err        (soft_err),
        .channel_up      (channel_up),
        .lane_up         (lane_up),
        // 系统
        .mmcm_not_locked (!mmcm_not_locked_c),
        .user_clk        (user_clk_c),
        .sync_clk        (sync_clk_c),
        .reset_pb        (sysreset_from_support_c),
        .gt_rxcdrovrden_in (1'b0),
        .power_down      (1'b0),
        .loopback        (loopback),
        .pma_init        (pma_init_c),
        .gt_pll_lock     (gt_pll_lock),
        // QPLL 共享四件套
        .gt_qpllclk_quad1_in     (gt_qpllclk_shared),
        .gt_qpllrefclk_quad1_in  (gt_qpllrefclk_shared),
        .gt_qplllock_quad1_in    (gt_qplllock_shared),
        .gt_qpllrefclklost_quad1 (gt_qpllrefclklost_shared),
        .gt_to_common_qpllreset_out (gt_to_common_qpllreset_out),
        // DRP AXI4-Lite 悬空（与 A 同款）
        .s_axi_awaddr  (32'h0),
        .s_axi_awvalid (1'b0),
        .s_axi_awready (drp_awready_c),
        .s_axi_wdata   (32'h0),
        .s_axi_wstrb   (4'h0),
        .s_axi_wvalid  (1'b0),
        .s_axi_wready  (drp_wready_c),
        .s_axi_bvalid  (drp_bvalid_c),
        .s_axi_bresp   (drp_bresp_c),
        .s_axi_bready  (1'b0),
        .s_axi_araddr  (32'h0),
        .s_axi_arvalid (1'b0),
        .s_axi_arready (drp_arready_c),
        .s_axi_rdata   (drp_rdata_c),
        .s_axi_rvalid  (drp_rvalid_c),
        .s_axi_rresp   (drp_rresp_c),
        .s_axi_rready  (1'b0),
        // Misc
        .init_clk       (init_clk),
        .link_reset_out (link_reset_c),
        .bufg_gt_clr_out (bufg_gt_clr_c),
        .tx_out_clk     (tx_out_clk_c),
        .sys_reset_out  (sys_reset_c)
    );
endmodule
