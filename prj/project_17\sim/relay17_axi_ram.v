// =============================================================================
// relay17_axi_ram.v -- 行为级 AXI4 从机（512-bit 数据 / 32-bit 地址 / ID=4）
// -----------------------------------------------------------------------------
// 用于 R2/R3/R4 仿真替代 MIG：验证槽写引擎/描述符/门控读引擎/回收的**功能**，
// 不模拟 DDR 时序与校准（那由 MIG 模型单独覆盖，见 docs/PROGRESS）。
//
// 语义按 2023.1 MIG 本实例的实际契约：
//   · 512-bit 数据、AWLEN 0..255、窄突发不支持（awsize 应为 3'b110）
//   · 写：AW 握手锁存地址/长度，随后逐拍 W（WLAST 在末拍）
//   · 读：AR 握手锁存地址/长度，随后逐拍 R（RLAST 在末拍）
//   · inject_err=1 时对该次事务返回 SLVERR（用于覆盖 BRESP/RRESP 错误路径）
// =============================================================================
`timescale 1ns / 1ps

module relay17_axi_ram #(
    parameter integer MEM_BYTES = 262144,   // 256 KiB（128 槽 × 2 KiB）
    parameter integer AW        = 18
) (
    input  wire         clk,
    input  wire         rstn,

    input  wire [3:0]   awid,
    input  wire [31:0]  awaddr,
    input  wire [7:0]   awlen,
    input  wire [2:0]   awsize,
    input  wire [1:0]   awburst,
    input  wire         awvalid,
    output reg          awready,
    input  wire [511:0] wdata,
    input  wire [63:0]  wstrb,
    input  wire         wlast,
    input  wire         wvalid,
    output reg          wready,
    output reg  [3:0]   bid,
    output reg  [1:0]   bresp,
    output reg          bvalid,
    input  wire         bready,
    input  wire [3:0]   arid,
    input  wire [31:0]  araddr,
    input  wire [7:0]   arlen,
    input  wire [2:0]   arsize,
    input  wire [1:0]   arburst,
    input  wire         arvalid,
    output reg          arready,
    output reg  [511:0] rdata,
    output reg  [1:0]   rresp,
    output reg          rlast,
    output reg          rvalid,
    input  wire         rready,

    input  wire         inject_err,

    output reg  [31:0]  wr_bursts,
    output reg  [31:0]  wr_beats,
    output reg  [31:0]  rd_bursts,
    output reg  [31:0]  rd_beats,
    output reg  [31:0]  wr_bytes,
    output reg  [31:0]  rd_bytes
);

    reg [7:0] mem [0:MEM_BYTES-1];

    localparam [2:0] W_IDLE = 3'd0, W_DATA = 3'd1, W_RESP = 3'd2;
    localparam [2:0] R_IDLE = 3'd0, R_DATA = 3'd1;

    reg [2:0]  wst, rst;
    reg [31:0] w_addr;
    reg [7:0]  w_len, w_cnt;
    reg [3:0]  w_id;
    reg        w_err;
    reg [31:0] r_addr;
    reg [7:0]  r_len, r_cnt;
    reg [3:0]  r_id;
    reg        r_err;

    integer i;
    integer widx;
    integer ridx;

    always @* begin
        awready = (wst == W_IDLE);
        wready  = (wst == W_DATA);
        arready = (rst == R_IDLE);
    end

    // ---------------- 写通道 ----------------
    always @(posedge clk) begin
        if (!rstn) begin
            wst       <= W_IDLE;
            bvalid    <= 1'b0;
            bresp     <= 2'b00;
            bid       <= 4'd0;
            w_cnt     <= 8'd0;
            wr_bursts <= 32'd0;
            wr_beats  <= 32'd0;
            wr_bytes  <= 32'd0;
            w_err     <= 1'b0;
        end else begin
            case (wst)
            W_IDLE: begin
                if (awvalid && awready) begin
                    w_addr <= awaddr;
                    w_len  <= awlen;
                    w_cnt  <= 8'd0;
                    w_id   <= awid;
                    w_err  <= inject_err;
                    wst    <= W_DATA;
                    wr_bursts <= wr_bursts + 32'd1;
                end
            end
            W_DATA: begin
                if (wvalid && wready) begin
                    widx = w_addr + (w_cnt << 6);
                    for (i = 0; i < 64; i = i + 1) begin
                        if (wstrb[i] && (widx + i) < MEM_BYTES) begin
                            mem[widx + i] <= wdata[i*8 +: 8];
                        end
                    end
                    wr_beats <= wr_beats + 32'd1;
                    wr_bytes <= wr_bytes + 32'd64;
                    if (wlast) begin
                        bvalid <= 1'b1;
                        bid    <= w_id;
                        bresp  <= w_err ? 2'b10 : 2'b00;
                        wst    <= W_RESP;
                    end else begin
                        w_cnt  <= w_cnt + 8'd1;
                    end
                end
            end
            W_RESP: begin
                if (bvalid && bready) begin
                    bvalid <= 1'b0;
                    wst    <= W_IDLE;
                end
            end
            default: wst <= W_IDLE;
            endcase
        end
    end

    // ---------------- 读通道 ----------------
    always @(posedge clk) begin
        if (!rstn) begin
            rst      <= R_IDLE;
            rvalid   <= 1'b0;
            rlast    <= 1'b0;
            rresp    <= 2'b00;
            r_cnt    <= 8'd0;
            rd_bursts<= 32'd0;
            rd_beats <= 32'd0;
            rd_bytes <= 32'd0;
            r_err    <= 1'b0;
        end else begin
            case (rst)
            R_IDLE: begin
                if (arvalid && arready) begin
                    r_addr   <= araddr;
                    r_len    <= arlen;
                    r_cnt    <= 8'd0;
                    r_id     <= arid;
                    r_err    <= inject_err;
                    rd_bursts<= rd_bursts + 32'd1;
                    rst      <= R_DATA;
                    rvalid   <= 1'b1;
                    rresp    <= inject_err ? 2'b10 : 2'b00;
                    rlast    <= (arlen == 8'd0);
                end
            end
            R_DATA: begin
                if (rvalid && rready) begin
                    rd_beats <= rd_beats + 32'd1;
                    rd_bytes <= rd_bytes + 32'd64;
                    if (r_cnt == r_len) begin
                        rvalid <= 1'b0;
                        rlast  <= 1'b0;
                        rst    <= R_IDLE;
                    end else begin
                        r_cnt <= r_cnt + 8'd1;
                        rlast <= (r_cnt + 8'd1 == r_len);
                        // rdata 在下一拍有效（与上一拍同拍给出下一拍数据可能错一拍，
                        // 这里保持"数据在 valid 持续期间随索引更新"的简单模型）
                    end
                end
            end
            default: rst <= R_IDLE;
            endcase
        end
    end

    // 读数据在 valid 期间按当前索引组合给出（简化模型，保证握手正确）
    always @* begin
        ridx = r_addr + (r_cnt << 6);
        for (i = 0; i < 64; i = i + 1) begin
            rdata[i*8 +: 8] = ((ridx + i) < MEM_BYTES) ? mem[ridx + i] : 8'h00;
        end
    end

endmodule
