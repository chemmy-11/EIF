// =============================================================================
// prj14_p2_classify.v — P2 流式 IPv4/UDP 分类器
// -----------------------------------------------------------------------------
// 依据：docs/contracts/prj14_internal_record_v1.md §2（DATA 负载 = 完整 IPv4 报文
//       原样，不含以太网头/FCS，长度 20…2048）
//
// 输入：prj14_mac 的 RX AXIS（8 位，**无 tready**，tdata 不含 FCS —— 该结论由
//       docs/VERIFY_prj14_mac_2026-12-03.md §3 实测给出，不是读码猜的）
// 输出：被采纳帧的 IPv4 报文逐字节流出，tlast 同拍给出 {ok, len}
//
// 采纳条件（全部满足才算 ok=1）
//   E1 ethertype == cfg_ethertype（默认 0x0800）
//   E2 IPv4 version == 4
//   E3 IHL >= 5（选项允许，UDP 偏移按 IHL 动态计算，不写死 14+20）
//   E4 protocol == UDP（默认 17）
//   E5 目的 IPv4 == cfg_local_ip（线上字节序：首字节落 [31:24]）
//   E6 UDP 目的端口 == cfg_local_port
//   E7 IPv4 total_length 在 [20, MAX_PAYLOAD]
//   E8 实际收到的 IPv4 字节数 == total_length（短了算截断，长了按以太填充丢弃）
//   E9 上游 MAC 没报坏帧（s_tuser == 0）
//
// 设计要点
//   · 不缓冲：字节边收边吐，任何一条检查在帧尾才失败时，用 ok=0 通知下游丢弃该槽
//     （下游 prj14_slot_pool 必须支持「写了但作废」）。
//   · 以太填充：只吐 total_length 个字节，超出部分静默丢弃（E8 已保证长度吻合）。
//   · 无 tready：本模块每拍必吞，不能反压（MAC 侧本来也没反压）。
//
// 未实现（首版明确不做，避免用没验证的路径冒充功能）
//   · VLAN 标签（0x8100）不解析，按 E1 直接丢
//   · IP 分片（flags/frag 非零）不特判，整包按普通报文处理
//   · 不校验 IPv4 头校验和、不校验 UDP 长度
// =============================================================================
`default_nettype none

`include "prj14_pkg.vh"

module prj14_p2_classify #(
    parameter integer MAX_PAYLOAD = 2048,
    parameter [7:0]   UDP_PROTO   = 8'd17
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        enable,                  // 0 = 全部丢弃（但不阻塞流）

    // ---- 角色相关配置（由 VIO / 参数给出）----
    input  wire [47:0] cfg_dst_mac,
    input  wire [31:0] cfg_local_ip,            // 线上首字节在 [31:24]
    input  wire [15:0] cfg_local_port,
    input  wire [15:0] cfg_ethertype,           // 默认 16'h0800

    // ---- 输入：MAC RX AXIS（无 tready）----
    input  wire [7:0]  s_tdata,
    input  wire        s_tvalid,
    input  wire        s_tlast,
    input  wire        s_tuser,

    // ---- 输出：IPv4 报文流 ----
    output reg  [7:0]  m_tdata,
    output reg         m_tvalid,
    output reg         m_tlast,
    output reg         m_ok,                    // 与 m_tlast 同拍，1 = 采纳
    output reg  [11:0] m_len,                   // 与 m_tlast 同拍，字节数

    // ---- 计数（16 位饱和）----
    output reg  [15:0] keep_frames,
    output reg  [15:0] drop_frames,
    output reg  [15:0] drop_trunc,              // 单独统计 E8 截断
    output reg  [15:0] drop_filter              // 单独统计 E1..E6 不过
);

    localparam [15:0] ETH_HDR = 16'd14;

    // -------------------------------------------------------------------------
    // 帧内状态
    // -------------------------------------------------------------------------
    reg [15:0] pos;         // 当前字节在以太帧内的偏移（0 起）
    reg [15:0] emit_cnt;    // 本帧已吐出的字节数
    reg [15:0] ip_len;      // IPv4 total_length
    reg [15:0] udp_off;     // 14 + IHL*4
    reg        len_known;

    reg [39:0] dst_acc;
    reg dst_ok;
    reg [15:0] et_acc;
    reg [31:0] ip_acc;
    reg [15:0] port_acc;

    reg e1_ok, e2_ok, e3_ok, e4_ok, e5_ok, e6_ok, e7_ok;

    // 发送上限：无论 total_length 写多大，**硬顶 MAX_PAYLOAD**（一个槽只有 2 KiB）。
    // 总长度未知时也按 MAX_PAYLOAD 放行，因为前 4 字节必须在知道长度之前吐出。
    // 曾经的错误：写成 `len_known ? ip_len : MAX_PAYLOAD`，会让 ip_len=2928 的超长帧
    // 真的吐出 2928 字节（实测 T11），虽然 ok=0 但足以写爆下游槽池。见
    // docs/VERIFY_prj14_p2_classify_2026-12-03.md。
    wire [15:0] emit_lim  = (len_known && (ip_len <= MAX_PAYLOAD[15:0]))
                            ? ip_len : MAX_PAYLOAD[15:0];
    wire        emit_now  = (pos >= ETH_HDR) && (emit_cnt < emit_lim);

    // 帧尾判定（组合）
    wire hdr_all_ok = dst_ok & e1_ok & e2_ok & e3_ok & e4_ok & e5_ok & e6_ok & e7_ok;
    wire len_match  = len_known && (emit_cnt + (emit_now ? 16'd1 : 16'd0) == ip_len);
    wire ok_now     = enable & hdr_all_ok & len_match & ~s_tuser;

    always @(posedge clk) begin
        if (rst) begin
            pos        <= 16'd0;
            emit_cnt   <= 16'd0;
            ip_len     <= 16'd0;
            udp_off    <= 16'd34;
            len_known  <= 1'b0;
            dst_acc    <= 40'd0;
            dst_ok     <= 1'b0;
            et_acc     <= 16'd0;
            ip_acc     <= 32'd0;
            port_acc   <= 16'd0;
            e1_ok <= 1'b0; e2_ok <= 1'b0; e3_ok <= 1'b0; e4_ok <= 1'b0;
            e5_ok <= 1'b0; e6_ok <= 1'b0; e7_ok <= 1'b0;
            m_tdata  <= 8'd0;
            m_tvalid <= 1'b0;
            m_tlast  <= 1'b0;
            m_ok     <= 1'b0;
            m_len    <= 12'd0;
            keep_frames <= 16'd0;
            drop_frames <= 16'd0;
            drop_trunc  <= 16'd0;
            drop_filter <= 16'd0;
        end else begin
            // ---- 默认：输出无效 ----
            m_tvalid <= 1'b0;
            m_tlast  <= 1'b0;
            m_ok     <= 1'b0;

            if (s_tvalid) begin
                if (pos < 16'd5) dst_acc <= {dst_acc[31:0], s_tdata};
                if (pos == 16'd5) dst_ok <= ({dst_acc, s_tdata} == cfg_dst_mac);
                // ---------------- 字段捕获与判定 ----------------
                case (pos)
                    16'd12: et_acc[15:8] <= s_tdata;
                    16'd13: begin
                        et_acc[7:0] <= s_tdata;
                        e1_ok <= ({et_acc[15:8], s_tdata} == cfg_ethertype);
                    end
                    16'd14: begin
                        e2_ok    <= (s_tdata[7:4] == 4'h4);
                        e3_ok    <= (s_tdata[3:0] >= 4'h5);
                        udp_off  <= ETH_HDR + {10'd0, s_tdata[3:0], 2'b00};
                    end
                    16'd16: ip_len[15:8] <= s_tdata;
                    16'd17: begin
                        ip_len[7:0] <= s_tdata;
                        e7_ok <= (({ip_len[15:8], s_tdata} >= 16'd20) &&
                                  ({ip_len[15:8], s_tdata} <= MAX_PAYLOAD[15:0]));
                        len_known <= 1'b1;
                    end
                    16'd23: e4_ok <= (s_tdata == UDP_PROTO);
                    default: ;
                endcase

                // 源 IP 26..29 不收；目的 IP 30..33
                if (pos >= 16'd30 && pos <= 16'd33) begin
                    ip_acc <= {ip_acc[23:0], s_tdata};
                    if (pos == 16'd33)
                        e5_ok <= ({ip_acc[23:0], s_tdata} == cfg_local_ip);
                end

                // UDP 目的端口：位置随 IHL 变化
                if (pos == (udp_off + 16'd2)) begin
                    port_acc[15:8] <= s_tdata;
                end else if (pos == (udp_off + 16'd3)) begin
                    port_acc[7:0] <= s_tdata;
                    e6_ok <= ({port_acc[15:8], s_tdata} == cfg_local_port);
                end

                // ---------------- 输出 ----------------
                if (emit_now) begin
                    m_tvalid  <= 1'b1;
                    m_tdata   <= s_tdata;
                    emit_cnt  <= emit_cnt + 16'd1;
                end

                // ---------------- 帧尾 ----------------
                if (s_tlast) begin
                    m_tlast <= 1'b1;
                    m_ok    <= ok_now;
                    m_len   <= emit_cnt + (emit_now ? 16'd1 : 16'd0);

                    if (ok_now) begin
                        if (keep_frames != 16'hFFFF) keep_frames <= keep_frames + 16'd1;
                    end else begin
                        if (drop_frames != 16'hFFFF) drop_frames <= drop_frames + 16'd1;
                        // 截断（E8）与过滤（E1..E6）分开统计，便于现场定位
                        if (!len_match) begin
                            if (drop_trunc != 16'hFFFF) drop_trunc <= drop_trunc + 16'd1;
                        end else begin
                            if (drop_filter != 16'hFFFF) drop_filter <= drop_filter + 16'd1;
                        end
                    end

                    // 复位帧内状态
                    pos       <= 16'd0;
                    emit_cnt  <= 16'd0;
                    len_known <= 1'b0;
                    dst_ok <= 1'b0;
                    e1_ok <= 1'b0; e2_ok <= 1'b0; e3_ok <= 1'b0; e4_ok <= 1'b0;
                    e5_ok <= 1'b0; e6_ok <= 1'b0; e7_ok <= 1'b0;
                    ip_len <= 16'd0;
                end else begin
                    pos <= pos + 16'd1;
                end
            end
        end
    end

endmodule

`default_nettype wire
