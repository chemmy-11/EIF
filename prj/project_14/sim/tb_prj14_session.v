// =============================================================================
// tb_prj14_session.v — 会话/握手/信用自检（2026-12-03）
// -----------------------------------------------------------------------------
// 判据
//   S1  角色 A：link_up 上升 → 产生**非零**会话号并发出 HELLO（cap_word 字段正确）
//   S2  收到对端合法 HELLO（角色 B、ver 1.0、config_id 一致、会话号相同）→ hs_done=1
//   S3  DATA 序号连续 → cnt_data_ok 递增、exp_seq 推进
//   S4  DATA 序号有缺口 → cnt_data_gap=1、exp_seq 跳到 r_seq+1（不要求重传）
//   S5  未握手后的会话号不匹配 DATA → cnt_data_bad_sess 递增、err_code=E_DATA_SESS
//   S6  CREDIT/ACK 是累计值：更大的接受、更小的幂等忽略
//   S7  HELLO 参数错（config_id 不符）→ cnt_hello_bad 递增、err_code=E_HELLO_CFG
//   S8  BYE → hs_done 归零、会话号**变化**、重新发 HELLO
//   S9  credit_grant 变化 → tx_credit_req 脉冲且值正确
//   S10 角色 B：link_up 不主动发 HELLO；收到 A 的 HELLO 后采纳会话并回带同一个
//   S11 重建后旧会话的 DATA 必须被拒（按 D8）
//
// 驱动纪律：所有驱动只在 negedge；r_valid 为单拍脉冲。
// =============================================================================
`timescale 1ns/1ps

module tb_prj14_session;

    reg clk = 1'b0;
    always #3.2 clk = ~clk;                 // 156.25 MHz（Aurora 域）
    reg rst = 1'b1;

    reg         role = 1'b0;                // 先测角色 A
    reg  [15:0] config_id = 16'hA55A;
    reg  [31:0] session_seed = 32'h0000_1000;
    reg         link_up = 1'b0;

    reg         r_valid = 1'b0;
    reg  [7:0]  r_type  = 8'd0;
    reg  [31:0] r_session = 32'd0;
    reg  [31:0] r_seq = 32'd0;
    reg  [63:0] r_hello = 64'd0;

    reg  [31:0] credit_grant = 32'd32;
    reg  [31:0] frames_done = 32'd0;
    reg  [15:0] frames_rx = 16'd0;

    wire [31:0] cur_session;
    wire        hs_done;
    wire [7:0]  tx_type_ctl;
    wire        tx_hello_req, tx_credit_req, tx_ack_req, tx_bye_req;
    wire [63:0] tx_hello_cap;
    wire [31:0] tx_credit_val, tx_ack_val;
    wire [15:0] cnt_data_ok, cnt_data_bad_sess, cnt_data_gap;
    wire [15:0] cnt_hello_ok, cnt_hello_bad, cnt_credit, cnt_ack, cnt_bye, cnt_rebuild;
    wire [3:0]  err_code;
    wire        err_pulse;
    wire [31:0] snap_credit, snap_ack, exp_seq;

    prj14_session u_dut (
        .clk(clk), .rst(rst),
        .role(role), .config_id(config_id), .session_seed(session_seed), .link_up(link_up),
        .r_valid(r_valid), .r_type(r_type), .r_session(r_session), .r_seq(r_seq), .r_hello(r_hello),
        .credit_grant(credit_grant), .frames_done(frames_done), .frames_rx(frames_rx),
        .cur_session(cur_session), .hs_done(hs_done), .tx_type_ctl(tx_type_ctl),
        .tx_hello_req(tx_hello_req), .tx_hello_cap(tx_hello_cap),
        .tx_credit_req(tx_credit_req), .tx_credit_val(tx_credit_val),
        .tx_ack_req(tx_ack_req), .tx_ack_val(tx_ack_val), .tx_bye_req(tx_bye_req),
        .cnt_data_ok(cnt_data_ok), .cnt_data_bad_sess(cnt_data_bad_sess), .cnt_data_gap(cnt_data_gap),
        .cnt_hello_ok(cnt_hello_ok), .cnt_hello_bad(cnt_hello_bad),
        .cnt_credit(cnt_credit), .cnt_ack(cnt_ack), .cnt_bye(cnt_bye), .cnt_rebuild(cnt_rebuild),
        .err_code(err_code), .err_pulse(err_pulse),
        .snap_credit(snap_credit), .snap_ack(snap_ack), .exp_seq(exp_seq)
    );

    // ---- 脉冲捕获 ----
    reg hello_seen = 0, credit_seen = 0, ack_seen = 0, bye_seen = 0;
    reg [63:0] hello_cap_last = 0;
    reg [31:0] credit_last = 0, ack_last = 0;
    always @(posedge clk) begin
        if (tx_hello_req)  begin hello_seen  <= 1'b1; hello_cap_last  <= tx_hello_cap;  end
        if (tx_credit_req) begin credit_seen <= 1'b1; credit_last     <= tx_credit_val; end
        if (tx_ack_req)    begin ack_seen    <= 1'b1; ack_last        <= tx_ack_val;    end
        if (tx_bye_req)    begin bye_seen    <= 1'b1;                                   end
    end

    integer fail_cnt = 0, chk_cnt = 0, i;

    task chk(input [255:0] name, input integer got, input integer exp);
        begin
            chk_cnt = chk_cnt + 1;
            if (got !== exp) begin
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] %0s got=%0d exp=%0d", name, got, exp);
            end
        end
    endtask

    // 发一条记录事件
    task rec(input integer typ, input [31:0] sess, input [31:0] sq, input [63:0] hello);
        begin
            @(negedge clk);
            r_valid   = 1'b1;
            r_type    = typ[7:0];
            r_session = sess;
            r_seq     = sq;
            r_hello   = hello;
            @(negedge clk);
            r_valid   = 1'b0;
            repeat (3) @(negedge clk);
        end
    endtask

    // 构造 HELLO 负载
    function [63:0] hello_w(input integer rl, input [7:0] vmaj, input [7:0] vmin,
                            input [15:0] cfg, input [23:0] resv);
        begin
            hello_w = {resv, cfg, vmin, vmaj, rl[7:0]};
        end
    endfunction

    // 必须与契约 §2 的类型码一致（不是 1 基索引）：
    //   DATA=0x00 HELLO=0x01 CREDIT=0x02 ACK=0x03 BYE=0x04
    localparam integer T_DATA = 0, T_HELLO = 1, T_CREDIT = 2, T_ACK = 3, T_BYE = 4;

    reg [31:0] sess_a;

    initial begin
        $display("=== tb_prj14_session start ===");
        repeat (6) @(negedge clk);
        rst = 1'b0;
        repeat (4) @(negedge clk);

        // ---------------- 角色 A ----------------
        role = 1'b0;
        chk_cnt = chk_cnt + 1;
        if (hs_done !== 1'b0) begin fail_cnt = fail_cnt + 1; $display("[FAIL] S0 复位后 hs_done 应为 0"); end

        // S1 链路上升 → 新会话 + HELLO
        link_up = 1'b1;
        repeat (6) @(negedge clk);
        sess_a = cur_session;
        chk_cnt = chk_cnt + 1;
        if (sess_a == 32'd0) begin fail_cnt = fail_cnt + 1; $display("[FAIL] S1 会话号为 0"); end
        chk("S1 hello_seen", hello_seen, 1);
        chk_cnt = chk_cnt + 1;
        if (hello_cap_last !== {24'd0, config_id, 8'd0, 8'd1, 8'd0}) begin
            fail_cnt = fail_cnt + 1;
            $display("[FAIL] S1 cap_word=%016X exp=%016X", hello_cap_last,
                     {24'd0, config_id, 8'd0, 8'd1, 8'd0});
        end

        // S7 先测坏 HELLO（config_id 不符）
        rec(T_HELLO, sess_a, 32'd0, hello_w(1, 8'd1, 8'd0, 16'h1234, 24'd0));
        chk("S7 hello_bad", cnt_hello_bad, 1);
        chk("S7 err_code", err_code, 3);
        chk("S7 hs_done", hs_done, 0);

        // S2 合法 HELLO → 握手完成
        rec(T_HELLO, sess_a, 32'd0, hello_w(1, 8'd1, 8'd0, config_id, 24'd0));
        chk("S2 hs_done", hs_done, 1);
        chk("S2 hello_ok", cnt_hello_ok, 1);

        // S9 信用上报
        credit_seen = 1'b0;
        credit_grant = 32'd52;
        frames_done = 32'd100001;
        repeat (4) @(negedge clk);
        chk("S9 credit_req", credit_seen, 1);
        chk("S9 credit_val", credit_last, 52);
        chk("S9 ack_req", ack_seen, 1);
        chk("S9 ack_val", ack_last, 100001);

        // S3 连续 DATA
        rec(T_DATA, sess_a, 32'd0, 64'd0);
        rec(T_DATA, sess_a, 32'd1, 64'd0);
        rec(T_DATA, sess_a, 32'd2, 64'd0);
        chk("S3 data_ok", cnt_data_ok, 3);
        chk("S3 exp_seq", exp_seq, 3);

        // S4 序号缺口
        rec(T_DATA, sess_a, 32'd5, 64'd0);
        chk("S4 gap", cnt_data_gap, 1);
        chk("S4 exp_seq", exp_seq, 6);

        // S5 会话号不匹配
        rec(T_DATA, 32'hCAFE, 32'd6, 64'd0);
        chk("S5 bad_sess", cnt_data_bad_sess, 1);
        chk("S5 err_code", err_code, 7);

        // S6 CREDIT / ACK 累计值
        rec(T_CREDIT, sess_a, 32'd20, 64'd0);
        chk("S6 credit", snap_credit, 20);
        rec(T_CREDIT, sess_a, 32'd10, 64'd0);          // 更小 → 幂等忽略
        chk("S6 credit_idem", snap_credit, 20);
        chk("S6 credit_cnt", cnt_credit, 1);
        rec(T_ACK, sess_a, 32'd100, 64'd0);
        chk("S6 ack", snap_ack, 100);
        rec(T_ACK, sess_a, 32'd50, 64'd0);
        chk("S6 ack_idem", snap_ack, 100);
        chk("S6 ack_cnt", cnt_ack, 1);

        // S8 BYE → 重建：会话必须变化
        begin : s8
            reg [31:0] sess_old;
            sess_old = cur_session;
            rec(T_BYE, sess_a, 32'd0, 64'd0);
            chk("S8 hs_done", hs_done, 0);
            chk_cnt = chk_cnt + 1;
            if (cur_session == sess_old) begin
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] S8 重建后会话号没变 (%08X)", cur_session);
            end
            chk("S8 rebuild_cnt", cnt_rebuild >= 2, 1);
        end

        // S11 重建后旧会话的 DATA 必须被拒
        rec(T_DATA, sess_a, 32'd0, 64'd0);
        chk("S11 bad_sess", cnt_data_bad_sess, 2);

        // ---------------- 角色 B ----------------
        rst = 1'b1;
        repeat (4) @(negedge clk);
        rst = 1'b0;
        role = 1'b1;
        link_up = 1'b0;
        repeat (4) @(negedge clk);
        hello_seen = 1'b0;
        link_up = 1'b1;
        repeat (6) @(negedge clk);
        chk("S10 B 不主动发 HELLO", hello_seen, 0);
        chk("S10 B hs_done", hs_done, 0);

        // B 收到 A 的 HELLO → 采纳会话 + 回带
        hello_seen = 1'b0;
        rec(T_HELLO, 32'hDEADBEEF, 32'd0, hello_w(0, 8'd1, 8'd0, config_id, 24'd0));
        chk("S10 B cur_session", cur_session, 32'hDEADBEEF);
        chk("S10 B hs_done", hs_done, 1);
        chk("S10 B 回带 HELLO", hello_seen, 1);
        chk_cnt = chk_cnt + 1;
        if (hello_cap_last[7:0] !== 8'd1) begin
            fail_cnt = fail_cnt + 1;
            $display("[FAIL] S10 B 的 cap_word role 位应为 1，实际 %0d", hello_cap_last[7:0]);
        end

        // B 侧数据用采纳的会话号
        rec(T_DATA, 32'hDEADBEEF, 32'd0, 64'd0);
        chk("S10 B data_ok", cnt_data_ok, 1);

        $display("[INFO] final: sess=%08X hs=%b data_ok=%0d bad=%0d gap=%0d hello_ok=%0d hello_bad=%0d credit=%0d ack=%0d bye=%0d rebuild=%0d",
                 cur_session, hs_done, cnt_data_ok, cnt_data_bad_sess, cnt_data_gap,
                 cnt_hello_ok, cnt_hello_bad, cnt_credit, cnt_ack, cnt_bye, cnt_rebuild);
        $display("[INFO] total checks = %0d", chk_cnt);
        if (fail_cnt == 0) $display("TEST_PASS cases=11");
        else               $display("TEST_FAIL failures=%0d", fail_cnt);
        $finish;
    end

    initial begin
        #2000000;
        $display("TEST_FAIL watchdog");
        $finish;
    end

endmodule
