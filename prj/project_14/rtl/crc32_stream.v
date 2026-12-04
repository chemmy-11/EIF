// =============================================================================
// crc32_stream.v — 流式 CRC-32（反射形，每次 1 字节）
// -----------------------------------------------------------------------------
// 契约：docs/contracts/prj14_internal_record_v1.md §4
//   poly 0x04C11DB7（反射形 0xEDB88320），init 0xFFFFFFFF，xorout 0xFFFFFFFF，
//   输入输出均反射，覆盖「16 B 头 + 负载」，不含 CRC 字段自身。
//
// 为什么用逐位展开而不是查表（2026-12-03 修订）
//   首版用半字节查表，模块级探针（喂标准向量 "123456789"）实测输出 0x651F2550，
//   而同一算法的逐位实现给出 0xCBF43926（正确，且 Python 参考与 zlib 一致）。
//   查表版本与参考算法不等价，且从整条记录反推信息量太低、定位成本高。
//   现在直接展开 8 次移位，与参考实现逐字对应：
//       c = crc ^ data
//       重复 8 次: c = (c >> 1) ^ (c[0] ? 0xEDB88320 : 0)
//   代价是组合深度约 8 级（每级 32 位右移 + 条件异或）。156.25 MHz 下是否收敛
//   由阶段 4 的实现时序报告裁定；若 WNS 不够，再把这里换成经过独立验证的
//   并行查表实现，并**先用标准向量复测**后再上线。
//
// init 与 valid 可以同拍
//   `init` 只决定本拍计算基值取 0xFFFFFFFF，不吞掉同拍的有效字节。
//   两个调用方（record_tx 的 send_req 拍、record_rx 的 R_IDLE 捕获拍）都会在
//   init 拍之后紧接着发第一个字节，这条语义是必须的。
//
// 接口：init 单拍高；valid 该拍 data 有效；crc 为内部未 xorout 值，最终 CRC = ~crc
// =============================================================================
`default_nettype none

module crc32_stream (
    input  wire        clk,
    input  wire        rst,
    input  wire        init,
    input  wire        valid,
    input  wire [7:0]  data,
    output wire [31:0] crc
);

    localparam [31:0] POLY = 32'hEDB8_8320;

    reg  [31:0] crc_reg;

    // init 只换基值，不吞字节
    // 注意按位取反语义：-- 说明见文件头；这里先 XOR 进数据字节，再做 8 次反射移位
    wire [31:0] crc_base = init ? 32'hFFFF_FFFF : crc_reg;

    // ---- 逐位展开（与参考实现逐字对应）----
    wire [31:0] c0 = crc_base ^ {24'd0, data};
    wire [31:0] c1 = (c0 >> 1) ^ (c0[0] ? POLY : 32'd0);
    wire [31:0] c2 = (c1 >> 1) ^ (c1[0] ? POLY : 32'd0);
    wire [31:0] c3 = (c2 >> 1) ^ (c2[0] ? POLY : 32'd0);
    wire [31:0] c4 = (c3 >> 1) ^ (c3[0] ? POLY : 32'd0);
    wire [31:0] c5 = (c4 >> 1) ^ (c4[0] ? POLY : 32'd0);
    wire [31:0] c6 = (c5 >> 1) ^ (c5[0] ? POLY : 32'd0);
    wire [31:0] c7 = (c6 >> 1) ^ (c6[0] ? POLY : 32'd0);
    wire [31:0] c8 = (c7 >> 1) ^ (c7[0] ? POLY : 32'd0);

    always @(posedge clk) begin
        if (rst) begin
            crc_reg <= 32'hFFFF_FFFF;
        end else if (valid) begin
            crc_reg <= c8;              // valid 优先：同拍 init 时 c8 已从 FFFFFFFF 起算
        end else if (init) begin
            crc_reg <= 32'hFFFF_FFFF;
        end
    end

    assign crc = crc_reg;

endmodule

`default_nettype wire
