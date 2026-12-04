// =============================================================================
// tb_prj14_pat.vh — 双端仿真的帧形态共享函数（生成器与计分板必须用同一套）
// -----------------------------------------------------------------------------
// 为什么帧索引要编码到报文里：
//   误差注入 / 满槽丢帧会让接收侧看到「有缺口」的帧序列。若只按到达顺序比对，
//   缺口会让后面每一帧都错位，报出来的失败点数没有诊断价值。把帧索引写进
//   UDP 负载前 4 字节后，接收侧先读出索引，再按该索引重算其余字节 —— 这样
//   「丢了几帧、丢在哪、剩下的对不对」三件事互相独立可判。
//
// 报文形态（A2 已签收样包形态，见 docs/contracts/prj14_internal_record_v1.md §5
// G7/G8：UDP 端口 47001、10.10.0.1 → 板卡本地 IP）：
//   IPv4 包 [0..19]   IPv4 头（IHL=5, TTL=64, proto=17，头校验和按 RFC791 算）
//           [20..27]  UDP 头（sport=5000, dport=47001, len=L-20, cksum=0）
//           [28..31]  帧索引（小端）
//           [32..L-1] 确定性负载 (fi*7 + (o-32)*13 + 0x5A) & 0xFF
//
// 长度分布（tb_ip_len）：每 16 帧覆盖一次大帧（2048/1472/1200/100/64），
// 其余取 28..35 —— 记录长度 = 20 + L = 48..55，尾拍余数 0..7 **全部覆盖**。
// =============================================================================
`ifndef TB_PRJ14_PAT_VH
`define TB_PRJ14_PAT_VH

  localparam [15:0] TB_UDP_DPORT = 16'd47001;
  localparam [15:0] TB_UDP_SPORT = 16'd5000;

  // ---- CRC-32（反射 0xEDB88320，init/xorout 0xFFFFFFFF）的 4 位查表 ----
  // 逐位算 8 次对 100k 帧太慢，这里先建 16 项 4 位表，每字节 2 次查表。
  reg [31:0] tb_t4 [0:15];
  integer    tb_ti, tb_tj;
  reg [31:0] tb_tc;

  initial begin
    for (tb_ti = 0; tb_ti < 16; tb_ti = tb_ti + 1) begin
      tb_tc = tb_ti;
      for (tb_tj = 0; tb_tj < 4; tb_tj = tb_tj + 1)
        tb_tc = tb_tc[0] ? ((tb_tc >> 1) ^ 32'hEDB88320) : (tb_tc >> 1);
      tb_t4[tb_ti] = tb_tc;
    end
  end

  function [31:0] tb_crc32_b(input [31:0] crc, input [7:0] d);
    reg [31:0] c;
    begin
      c = (crc >> 4) ^ tb_t4[(crc ^ {28'd0, d[3:0]}) & 32'h0000000F];
      c = (c >> 4)  ^ tb_t4[(c   ^ {28'd0, d[7:4]}) & 32'h0000000F];
      tb_crc32_b = c;
    end
  endfunction

  // ---- 帧长度表 ----
  // 注意：短包长度必须 ≥ 32。帧索引编码在 IPv4 包偏移 28..31，而 IPv4+UDP 头
  //   正好占 0..27；若 L 取 28..31，索引字段根本不在包里，接收侧就会从
  //   FCS/填充里读出垃圾索引（实测 L=28 时读出 0）。所以短包取 32..39：
  //   记录长度 = 20 + L = 52..59，尾拍余数 (52..59)%8 = 4,5,6,7,0,1,2,3 —— 仍然
  //   覆盖全部 8 种尾拍余数。
  function integer tb_ip_len(input integer fi);
    integer m;
    begin
      m = fi % 16;
      case (m)
        0:       tb_ip_len = 2048;
        1:       tb_ip_len = 1500;
        2:       tb_ip_len = 1228;
        3:       tb_ip_len = 100;
        4:       tb_ip_len = 64;
        default: tb_ip_len = 32 + (fi % 8);   // 32..39
      endcase
    end
  endfunction

  // ---- IPv4 头校验和（RFC 791，覆盖 10 个 16 位字，校验和字段先置 0）----
  // 注意：不要对 integer 形参做位选（部分工具不支持），统一先落到 reg 再选。
  function [15:0] tb_ip_cksum(input integer L, input integer fi, input [31:0] sip, input [31:0] dip);
    reg [31:0] s;
    reg [15:0] l16, f16;
    begin
      l16 = L;
      f16 = fi;
      s = 32'h00004500 + {16'd0, l16} + {16'd0, f16} + 32'h00000000 + 32'h00004011
        + {16'd0, sip[31:16]} + {16'd0, sip[15:0]}
        + {16'd0, dip[31:24], dip[23:16]}
        + {16'd0, dip[15:8],  dip[7:0]};
      s = (s & 32'h0000FFFF) + (s >> 16);
      s = (s & 32'h0000FFFF) + (s >> 16);
      tb_ip_cksum = ~s[15:0];
    end
  endfunction

  // ---- IPv4 包第 o 字节 ----
  function [7:0] tb_ip_byte(input integer fi, input integer L, input [31:0] sip, input [31:0] dip, input integer o);
    reg [15:0] ck, ulen;
    reg [31:0] fiu, lu;
    begin
      fiu  = fi;
      lu   = L;
      ck   = tb_ip_cksum(L, fi, sip, dip);
      ulen = lu[15:0] - 16'd20;
      if (o < 28) begin
        case (o)
          0:  tb_ip_byte = 8'h45;                     // version 4, IHL 5
          1:  tb_ip_byte = 8'h00;                     // TOS
          2:  tb_ip_byte = lu[15:8];                  // total_length
          3:  tb_ip_byte = lu[7:0];
          4:  tb_ip_byte = fiu[15:8];                 // identification
          5:  tb_ip_byte = fiu[7:0];
          6:  tb_ip_byte = 8'h00;
          7:  tb_ip_byte = 8'h00;
          8:  tb_ip_byte = 8'd64;                     // TTL
          9:  tb_ip_byte = 8'd17;                     // UDP
          10: tb_ip_byte = ck[15:8];
          11: tb_ip_byte = ck[7:0];
          12: tb_ip_byte = sip[31:24];
          13: tb_ip_byte = sip[23:16];
          14: tb_ip_byte = sip[15:8];
          15: tb_ip_byte = sip[7:0];
          16: tb_ip_byte = dip[31:24];                // 目的 = 板卡本地 IP
          17: tb_ip_byte = dip[23:16];
          18: tb_ip_byte = dip[15:8];
          19: tb_ip_byte = dip[7:0];
          20: tb_ip_byte = TB_UDP_SPORT[15:8];
          21: tb_ip_byte = TB_UDP_SPORT[7:0];
          22: tb_ip_byte = TB_UDP_DPORT[15:8];
          23: tb_ip_byte = TB_UDP_DPORT[7:0];
          24: tb_ip_byte = ulen[15:8];
          25: tb_ip_byte = ulen[7:0];
          default: tb_ip_byte = 8'h00;                // UDP 校验和置 0（IPv4 允许）
        endcase
      end else if (o < 32) begin
        case (o)
          28: tb_ip_byte = fiu[7:0];                  // 帧索引（小端）
          29: tb_ip_byte = fiu[15:8];
          30: tb_ip_byte = fiu[23:16];
          default: tb_ip_byte = fiu[31:24];
        endcase
      end else begin
        tb_ip_byte = (fi * 7 + (o - 32) * 13 + 32'h5A) & 32'hFF;
      end
    end
  endfunction

`endif // TB_PRJ14_PAT_VH
