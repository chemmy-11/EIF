// =============================================================================
// prj14_cdc_fifo.v — 格雷码指针异步 FIFO（跨时钟域）
// -----------------------------------------------------------------------------
// 为什么自己写而不是用 XPM
//   Vivado 2023.1 的 XPM 行为模型不在 data/verilog/src/xpm 下（实测 Test-Path 为
//   False，全盘也没有 xpm_fifo_async*.v），要让 xsim 跑通就得先解决预编译库路径，
//   属于把不确定性引入验证链。这个 FIFO 是跨域描述符与槽回收共用的基础件，
//   自己写反而能用仿真把「同步器 + 格雷码 + 空满」逐条测掉。
//
// 结构（经典 Cummings 风格）
//   · 存储用双口 RAM（读口寄存 → 1 拍读延迟，可推断成 BRAM）
//   · 指针二进制 → 格雷码后过 2FF 同步器跨域；格雷码保证跨域只变 1 位
//   · 满判定用「写指针格雷码 == {读指针同步值高 2 位取反, 其余位}」
//   · 空判定用「读指针格雷码 == 写指针同步值」
//
// 读接口（重要）
//   `rd_en` 只允许在 `!rd_empty` 时拉高；数据在**下一拍**出现在 `rd_data` 上，
//   同拍 `rd_valid` 为 1。即 1 拍读延迟，不是 show-ahead。
//
// 复位
//   两侧各自同步复位；`wr_rst`/`rd_rst` 都可异步拉高、同步释放（调用方负责），
//   本模块内部按同步复位处理。
//
// 深度必须是 2 的幂（ADDR_W 位地址）。
// =============================================================================
`default_nettype none

module prj14_cdc_fifo #(
    parameter integer WIDTH  = 8,
    parameter integer ADDR_W = 4                    // 深度 = 2^ADDR_W
) (
    // ---- 写侧 ----
    input  wire             wr_clk,
    input  wire             wr_rst,
    input  wire             wr_en,
    input  wire [WIDTH-1:0] wr_data,
    output wire             wr_full,

    // ---- 读侧 ----
    input  wire             rd_clk,
    input  wire             rd_rst,
    input  wire             rd_en,
    output reg  [WIDTH-1:0] rd_data,
    output reg              rd_valid,
    output wire             rd_empty
);

    localparam integer DEPTH = (1 << ADDR_W);

    // 所有跨域相关的指针寄存器都声明在这里：Vivado 要求先声明后使用
    // （实测 [VRFC 10-3380] identifier 'rgray' is used before its declaration）
    reg [ADDR_W:0] wbin      = 0;
    reg [ADDR_W:0] wgray     = 0;
    reg [ADDR_W:0] rbin      = 0;
    reg [ADDR_W:0] rgray     = 0;
    (* ASYNC_REG = "TRUE" *) reg [ADDR_W:0] rgray_w1  = 0, rgray_w2 = 0;   // 读指针 -> 写域
    (* ASYNC_REG = "TRUE" *) reg [ADDR_W:0] wgray_r1  = 0, wgray_r2 = 0;   // 写指针 -> 读域
    reg             wfull_r  = 0;                // 寄存版满标志（见下）

    function [ADDR_W:0] bin2gray(input [ADDR_W:0] b);
        bin2gray = b ^ (b >> 1);
    endfunction

    // -------------------------------------------------------------------------
    // 存储（双口，读口寄存）
    // -------------------------------------------------------------------------
    (* ram_style = "block" *) reg [WIDTH-1:0] mem [0:DEPTH-1];

    // -------------------------------------------------------------------------
    // 写侧
    // -------------------------------------------------------------------------

    // 关键：指针自增必须被 !wr_full 门控（Cummings 风格）。否则写满后 wgray_inc 继续变，
    // 格雷码满图案只成立一拍，full 会掉一拍再被允许写入 —— 实测表现为 16 深 FIFO 被写进 78 条。
    wire             wr_do     = wr_en && !wr_full;
    wire [ADDR_W:0]  wbin_inc  = wbin + (wr_do ? 1'b1 : 1'b0);
    wire [ADDR_W:0] wgray_inc = bin2gray(wbin_inc);

    // 满：写指针格雷码 == {读指针同步值高 2 位取反, 其余位}
    assign wr_full = wfull_r;

    always @(posedge wr_clk) begin
        if (wr_rst) begin
            wbin     <= 0;
            wfull_r  <= 1'b0;
            wgray    <= 0;
            rgray_w1 <= 0;
            rgray_w2 <= 0;
        end else begin
            rgray_w1 <= rgray;                     // 2FF 同步
            rgray_w2 <= rgray_w1;
            // 满标志寄存一拍（Cummings 风格）：填满 FIFO 的那一次写不能被自己挡住。
            // 组合版会让深度 N 的 FIFO 只装 N-1 条（实测 DEPTH=16 时 sent 停在 15）。
            wfull_r  <= (wgray_inc == {~rgray_w2[ADDR_W:ADDR_W-1], rgray_w2[ADDR_W-2:0]});
            if (wr_do) begin
                wbin  <= wbin_inc;
                wgray <= wgray_inc;
            end
        end
    end

    always @(posedge wr_clk) begin
        if (!wr_rst && wr_do) begin
            mem[wbin[ADDR_W-1:0]] <= wr_data;
        end
    end

    // -------------------------------------------------------------------------
    // 读侧
    // -------------------------------------------------------------------------

    assign rd_empty = (rgray == wgray_r2);

    always @(posedge rd_clk) begin
        if (rd_rst) begin
            rbin     <= 0;
            rgray    <= 0;
            wgray_r1 <= 0;
            wgray_r2 <= 0;
            rd_data  <= {WIDTH{1'b0}};
            rd_valid <= 1'b0;
        end else begin
            wgray_r1 <= wgray;                     // 2FF 同步
            wgray_r2 <= wgray_r1;

            rd_valid <= rd_en && !rd_empty;
            if (rd_en && !rd_empty) begin
                rd_data <= mem[rbin[ADDR_W-1:0]];
                rbin    <= rbin + 1'b1;
                rgray   <= bin2gray(rbin + 1'b1);
            end
        end
    end

endmodule

`default_nettype wire
