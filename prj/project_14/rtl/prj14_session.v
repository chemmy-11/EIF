// =============================================================================
// prj14_session.v — 会话/握手/信用/序号（光段控制面）
// -----------------------------------------------------------------------------
// 依据：docs/contracts/prj14_internal_record_v1.md
//   §2  类型表：DATA=0x00 / HELLO=0x01 / CREDIT=0x02 / ACK=0x03 / BYE=0x04
//   §2  HELLO 负载 8 B：role(1) ver_major(1) ver_minor(1) config_id(2) reserved(3)
//   §7  会话语义：A 建链时产生 session；B 回带同一个；两侧 role/ver/config_id 互检；
//       握手完成前不发 DATA；收到 DATA 时若未握手按 D8 丢弃；
//       DATA.seq 从 0 起每条 +1，接收端按序号判缺口；
//       CREDIT/ACK 的 seq 是**累计值**，收到比已记录更小的视为旧记录，幂等忽略；
//       BYE 或链路事件触发重建，重建后 session 必须变化。
//
// 时钟域
//   本模块整体工作在**一个域**（Aurora 用户时钟域）。`credit_grant` / `frames_done` /
//   `frames_rx` 这些来自其他域的输入，由父模块负责同步后再接进来 —— 本模块内部
//   不做 CDC。这条是硬约束，跨域直接接会得到偶发的错计数。
//   现状（2026-12-04 核实）：`frames_rx` 来自 prj14_slot_in 的 clk_rd = clk_aur，
//   同域；`frames_done` 来自 prj14_slot_out 的 clk_rd = clk_mac，**跨域**，
//   父模块 prj14_endpoint 已用 toggle 同步并重新计数后再接进来。
//
// 接口语义
//   · `r_*` 是「一条记录已被 record_rx 解出并通过 CRC/结构检查」的一拍事件
//     （r_valid 为脉冲；其余字段同拍有效）。
//   · `tx_*_req` 都是单拍请求脉冲，父模块据此让 record_tx 发一条控制记录。
//   · `tx_hello_cap` 是 HELLO 的 8 字节负载（record_tx 的 cap_word）。
//
// 序号连续性
//   接收端自己维护 exp_seq：等于 r_seq 时推进；不等则记缺口并跳到 r_seq+1
//   （不要求重传，M1 只统计，不重排）。
//
// 控制记录没有重传 ⇒ HELLO 必须重试
//   控制记录（HELLO/CREDIT/ACK/BYE）与 DATA 抢同一个槽池；槽满时接收端会把整条
//   控制记录丢掉（prj14_slot_out 的 pub_lost，计数进 cnt_drop_noslot）。
//   CREDIT/ACK 是累计值、丢了会被下一条覆盖，所以自愈；但 HELLO 是一次性握手，
//   丢了就再也回不来。实测（2026-12-04，tb_prj14_dual MODE=2 单侧重建）：B 回的
//   HELLO 落在 A 的满槽窗口被丢，A 永久停在 hs_done=0，而 B 以为已握手继续发 DATA。
//   因此本模块让**角色 A 在未握手期间周期性重发 HELLO**（每 4096 拍）；
//   角色 B 不重试 —— A 每重发一次 B 就再回一次，闭环由 A 侧保证。
// =============================================================================
`default_nettype none

`include "prj14_pkg.vh"

module prj14_session (
    input  wire        clk,
    input  wire        rst,

    // ---- 静态配置（角色/地址族）----
    input  wire        role,                // 0 = 角色 A，1 = 角色 B
    input  wire [15:0] config_id,
    input  wire [31:0] session_seed,        // 自由运行计数器取样，只在建链瞬间用
    input  wire        link_up,             // 光链路 up（已同步到本域）

    // ---- 收到的记录事件（一拍脉冲）----
    input  wire        r_valid,
    input  wire [7:0]  r_type,
    input  wire [31:0] r_session,
    input  wire [31:0] r_seq,
    input  wire [63:0] r_hello,             // HELLO 的 8 字节负载

    // ---- 本地状态（已同步到本域）----
    // credit_grant：本端**累计**交给对端的空槽数（契约 §2：CREDIT.seq 是累计值）。
    //   旧接口是 6 位的 slot_free 电平，被当成累计值发出去，收侧又只接受单调增，
    //   于是空槽数下降时旧的大值被永久保留 —— 信用只增不减。本轮改成累计计数器。
    input  wire [31:0] credit_grant,
    input  wire [31:0] frames_done,         // 已发完帧数（ACK 用，已在父模块跨域）
    input  wire [15:0] frames_rx,           // 已收帧数（不做协议用途，只进快照）

    // ---- 对外状态 ----
    output reg  [31:0] cur_session,
    output reg         hs_done,             // 握手完成
    output wire [7:0]  tx_type_ctl,         // 控制记录类型（父模块据此选 req_type）

    // ---- 发控制记录的请求（单拍）----
    output reg         tx_hello_req,
    output reg  [63:0] tx_hello_cap,
    output reg         tx_credit_req,
    output reg  [31:0] tx_credit_val,
    output reg         tx_ack_req,
    output reg  [31:0] tx_ack_val,
    output reg         tx_bye_req,

    // ---- 统计 ----
    output reg  [15:0] cnt_data_ok,
    output reg  [15:0] cnt_data_bad_sess,
    output reg  [15:0] cnt_data_gap,
    output reg  [15:0] cnt_hello_ok,
    output reg  [15:0] cnt_hello_bad,
    output reg  [15:0] cnt_credit,
    output reg  [15:0] cnt_ack,
    output reg  [15:0] cnt_bye,
    output reg  [15:0] cnt_rebuild,
    output reg  [3:0]  err_code,
    output reg         err_pulse,

    // ---- 快照（给 VIO / 计数器）----
    output reg  [31:0] snap_credit,         // 对端报告的累计空槽
    output reg  [31:0] snap_ack,            // 对端报告的累计已发完帧
    output reg  [31:0] exp_seq              // 期待的下一个 DATA 序号
);

    // ---- 记录类型 ----
    localparam [7:0] T_DATA   = 8'h00,
                     T_HELLO  = 8'h01,
                     T_CREDIT = 8'h02,
                     T_ACK    = 8'h03,
                     T_BYE    = 8'h04;

    // ---- 版本与能力字 ----
    localparam [7:0]  VER_MAJOR = 8'd1,
                     VER_MINOR = 8'd0;

    // ---- 错误码（与 err_pulse 同拍）----
    localparam [3:0] E_HELLO_RESV  = 4'd1;   // HELLO reserved 非零
    localparam [3:0] E_HELLO_VER   = 4'd2;   // 版本不匹配
    localparam [3:0] E_HELLO_CFG   = 4'd3;   // config_id 不匹配
    localparam [3:0] E_HELLO_ROLE  = 4'd4;   // 角色不是对端
    localparam [3:0] E_HELLO_SESS  = 4'd5;   // A 侧收到的 HELLO 会话号不对
    localparam [3:0] E_DATA_NOSESS = 4'd6;   // 未握手就收到 DATA
    localparam [3:0] E_DATA_SESS   = 4'd7;   // 会话号不匹配的 DATA

    // -------------------------------------------------------------------------
    // 链路沿检测
    // -------------------------------------------------------------------------
    reg link_up_d;
    reg [31:0] credit_grant_d;               // 上次上报的累计授予值
    reg [31:0] frames_done_d;                // 上次上报的已发完帧数
    reg [31:0] cur_session_q;                // 上一拍的会话号（用于会话变化检测）
    wire sess_chg = (cur_session != cur_session_q);

    // HELLO 重试计数器（见文件头「控制记录没有重传」一节）
    reg [11:0] hello_retry;
    wire link_rise = link_up && !link_up_d;
    wire link_fall = !link_up && link_up_d;

    // -------------------------------------------------------------------------
    // 会话号产生：每次重建都必须变化
    // -------------------------------------------------------------------------
    function [31:0] next_session(input [31:0] seed, input [31:0] prev);
        begin
            next_session = (seed == prev) ? (seed + 32'd1) : seed;
        end
    endfunction

    // -------------------------------------------------------------------------
    // HELLO 负载解析
    // -------------------------------------------------------------------------
    wire [7:0]  h_role  = r_hello[7:0];
    wire [7:0]  h_vmaj  = r_hello[15:8];
    wire [7:0]  h_vmin  = r_hello[23:16];
    wire [15:0] h_cfg   = r_hello[39:24];
    wire [23:0] h_resv  = r_hello[63:40];

    wire hello_resv_ok = (h_resv == 24'd0);
    wire hello_ver_ok  = (h_vmaj == VER_MAJOR) && (h_vmin == VER_MINOR);
    wire hello_cfg_ok  = (h_cfg == config_id);
    wire hello_role_ok = (h_role == {7'd0, !role});   // 必须是对端角色

    // 本端发出的 HELLO 能力字
    wire [63:0] my_cap = {24'd0, config_id, VER_MINOR, VER_MAJOR, {7'd0, role}};

    // -------------------------------------------------------------------------
    // 主逻辑
    // -------------------------------------------------------------------------
    integer k;

    always @(posedge clk) begin
        if (rst) begin
            cur_session      <= 32'd0;
            hs_done          <= 1'b0;
            link_up_d        <= 1'b0;
            tx_hello_req     <= 1'b0;
            tx_hello_cap     <= 64'd0;
            tx_credit_req    <= 1'b0;
            tx_credit_val    <= 32'd0;
            tx_ack_req       <= 1'b0;
            tx_ack_val       <= 32'd0;
            tx_bye_req       <= 1'b0;
            cnt_data_ok      <= 16'd0;
            cnt_data_bad_sess<= 16'd0;
            cnt_data_gap     <= 16'd0;
            cnt_hello_ok     <= 16'd0;
            cnt_hello_bad    <= 16'd0;
            cnt_credit       <= 16'd0;
            cnt_ack          <= 16'd0;
            cnt_bye          <= 16'd0;
            cnt_rebuild      <= 16'd0;
            err_code         <= 4'd0;
            err_pulse        <= 1'b0;
            snap_credit      <= 32'd0;
            snap_ack         <= 32'd0;
            exp_seq          <= 32'd0;
            credit_grant_d   <= 32'd0;
            frames_done_d    <= 32'd0;
            cur_session_q    <= 32'd0;
            hello_retry      <= 12'd0;
        end else begin
            link_up_d     <= link_up;
            cur_session_q <= cur_session;
            // 请求脉冲默认撤销
            tx_hello_req  <= 1'b0;
            tx_credit_req <= 1'b0;
            tx_ack_req    <= 1'b0;
            tx_bye_req    <= 1'b0;
            err_pulse     <= 1'b0;

            // 会话号一变，对端此前的累计信用/回执全部作废。
            // 单侧断链重建时另一侧 hs_done 一直为 1，不在这里清就会带着过期的
            // 大累计值继续发。放在最前面：同拍到达的 CREDIT/ACK 仍然生效。
            if (sess_chg) begin
                snap_credit <= 32'd0;
                snap_ack    <= 32'd0;
                credit_grant_d <= credit_grant;
                frames_done_d  <= frames_done;
            end

            // ---------------- 链路事件 ----------------
            if (link_fall) begin
                hs_done <= 1'b0;
                cnt_rebuild <= cnt_rebuild + 16'd1;
            end

            if (link_rise) begin
                hs_done         <= 1'b0;
                exp_seq         <= 32'd0;
                snap_credit     <= 32'd0;
                snap_ack        <= 32'd0;
                frames_done_d   <= 32'd0;
                credit_grant_d  <= 32'd0;
                cnt_rebuild     <= cnt_rebuild + 16'd1;
                if (!role) begin
                    // 角色 A：自己产生新会话并主动发 HELLO
                    cur_session <= next_session(session_seed, cur_session);
                    tx_hello_cap<= my_cap;
                    tx_hello_req<= 1'b1;
                end else begin
                    // 角色 B：等 A 的 HELLO 再采纳会话
                    cur_session <= 32'd0;
                end
            end

            // ---------------- 收到记录 ----------------
            if (r_valid && !(link_rise)) begin
                case (r_type)
                    T_HELLO: begin
                        if (!hello_resv_ok || !hello_ver_ok || !hello_cfg_ok || !hello_role_ok) begin
                            if (cnt_hello_bad != 16'hFFFF) cnt_hello_bad <= cnt_hello_bad + 16'd1;
                            err_pulse <= 1'b1;
                            err_code  <= !hello_resv_ok ? E_HELLO_RESV :
                                         !hello_ver_ok  ? E_HELLO_VER  :
                                         !hello_cfg_ok  ? E_HELLO_CFG  : E_HELLO_ROLE;
                        end else if (!role) begin
                            // A：会话号必须与自己发出的一致
                            if (r_session == cur_session) begin
                                hs_done <= 1'b1;
                                if (cnt_hello_ok != 16'hFFFF) cnt_hello_ok <= cnt_hello_ok + 16'd1;
                            end else begin
                                if (cnt_hello_bad != 16'hFFFF) cnt_hello_bad <= cnt_hello_bad + 16'd1;
                                err_pulse <= 1'b1;
                                err_code  <= E_HELLO_SESS;
                            end
                        end else begin
                            // B：采纳 A 的会话并回带同一个
                            cur_session  <= r_session;
                            hs_done      <= 1'b1;
                            if (!hs_done || cur_session != r_session)
                                exp_seq <= 32'd0;
                            tx_hello_cap <= my_cap;
                            tx_hello_req <= 1'b1;
                            if (cnt_hello_ok != 16'hFFFF) cnt_hello_ok <= cnt_hello_ok + 16'd1;
                        end
                    end

                    T_DATA: begin
                        if (!hs_done) begin
                            if (cnt_data_bad_sess != 16'hFFFF) cnt_data_bad_sess <= cnt_data_bad_sess + 16'd1;
                            err_pulse <= 1'b1;
                            err_code  <= E_DATA_NOSESS;
                        end else if (r_session != cur_session) begin
                            if (cnt_data_bad_sess != 16'hFFFF) cnt_data_bad_sess <= cnt_data_bad_sess + 16'd1;
                            err_pulse <= 1'b1;
                            err_code  <= E_DATA_SESS;
                        end else begin
                            if (cnt_data_ok != 16'hFFFF) cnt_data_ok <= cnt_data_ok + 16'd1;
                            if (r_seq == exp_seq) begin
                                exp_seq <= exp_seq + 32'd1;
                            end else begin
                                if (cnt_data_gap != 16'hFFFF) cnt_data_gap <= cnt_data_gap + 16'd1;
                                exp_seq <= r_seq + 32'd1;
                            end
                        end
                    end

                    T_CREDIT: begin
                        if (hs_done && (r_session == cur_session) && (r_seq > snap_credit)) begin
                            snap_credit <= r_seq;
                            if (cnt_credit != 16'hFFFF) cnt_credit <= cnt_credit + 16'd1;
                        end
                    end

                    T_ACK: begin
                        if (hs_done && (r_session == cur_session) && (r_seq > snap_ack)) begin
                            snap_ack <= r_seq;
                            if (cnt_ack != 16'hFFFF) cnt_ack <= cnt_ack + 16'd1;
                        end
                    end

                    T_BYE: begin
                        if (cnt_bye != 16'hFFFF) cnt_bye <= cnt_bye + 16'd1;
                        hs_done <= 1'b0;
                        cnt_rebuild <= cnt_rebuild + 16'd1;
                        exp_seq <= 32'd0;
                        snap_credit <= 32'd0;
                        snap_ack <= 32'd0;
                        // A 侧重建：换新会话并重发 HELLO；B 侧等 A 的新 HELLO
                        if (!role) begin
                            cur_session  <= next_session(session_seed, cur_session);
                            tx_hello_cap <= my_cap;
                            tx_hello_req <= 1'b1;
                        end else begin
                            cur_session <= 32'd0;
                        end
                    end

                    default: ;   // 未知类型由 record_rx 的 D3 拦掉，这里不再计数
                endcase
            end

            // ---------------- HELLO 重试（仅角色 A）----------------
            // 控制记录没有重传机制，而接收端控制记录与 DATA 抢同一个槽池：槽满时
            // 记录会被 pub_lost 丢掉（计数进 cnt_drop_noslot）。实测 2026-12-04
            // MODE=2 单侧重建：B 回的 HELLO 正好落在 A 的满槽窗口被丢，A 永远等不到
            // 回复，hs_done 起不来，而 B 一直按旧会话结论继续发 DATA —— 死锁。
            // 这里让角色 A 在未握手期间每 4096 拍（≈26 us @156.25 MHz）重发一次 HELLO。
            // 角色 B 不需要重试：A 每重发一次，B 就再回一次，闭环由 A 侧重试保证。
            if (hs_done || !link_up || role) begin
                hello_retry <= 12'd0;
            end else if (hello_retry == 12'hFFF) begin
                hello_retry  <= 12'd0;
                tx_hello_cap <= my_cap;
                tx_hello_req <= 1'b1;
            end else begin
                hello_retry <= hello_retry + 12'd1;
            end

            // ---------------- 主动上报信用 / 回执（累计值，只发变化）----------------
            if (hs_done) begin
                if (credit_grant != credit_grant_d) begin
                    tx_credit_req <= 1'b1;
                    tx_credit_val <= credit_grant;
                    credit_grant_d<= credit_grant;
                end
                if (frames_done != frames_done_d) begin
                    tx_ack_req <= 1'b1;
                    tx_ack_val <= frames_done;
                    frames_done_d <= frames_done;
                end
            end else begin
                credit_grant_d <= credit_grant;
                frames_done_d  <= frames_done;
            end
        end
    end

    // 控制记录类型输出：父模块在一次请求里据此选 req_type
    // 优先级：HELLO > BYE > CREDIT > ACK（同一拍只应该有一个请求）
    assign tx_type_ctl = tx_hello_req ? T_HELLO :
                         tx_bye_req   ? T_BYE   :
                         tx_credit_req? T_CREDIT: T_ACK;

endmodule

`default_nettype wire
