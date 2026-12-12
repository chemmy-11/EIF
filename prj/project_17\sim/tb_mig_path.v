// =============================================================================
// tb_mig_path.v -- R2：用 2023.1 生成的 MIG 仿真模型 + DDR4 器件模型跑全路径
// -----------------------------------------------------------------------------
// 与 tb_relay17 的差别：AXI 从机换成**真实 ddr4_0 IP**（含其仿真模型），因此覆盖
// 校准（init_calib_complete）、AXI 时序与 DDR 真实往返。
//
// 判据（任务书 R2）：
//   M1 校准完成；M2 校准前 0 笔 AXI；M3 一帧写入；M4 无坏响应；
//   M5 读回一帧；M6 逐字节一致；M7 槽归还。
// 运行：run_mig_sim.tcl 通过 launch_simulation 启动（自动带 IP 仿真文件）。
// =============================================================================
`timescale 1ns / 1ps

module tb_mig_path;

    // ---------------- 时钟 / 复位 ----------------
    reg clk_100m = 0;
    reg ui_clk_tb = 0;
    always #5.0 clk_100m = ~clk_100m;

    reg rst_n = 0;

    // ---------------- MIG ----------------
    wire ui_clk, ui_sync_rst, calib_done;
    wire mig_aresetn = ~ui_sync_rst;
    wire eng_rstn    = mig_aresetn & calib_done;

    wire [16:0] c0_ddr4_adr;
    wire [1:0]  c0_ddr4_ba;
    wire [0:0]  c0_ddr4_bg, c0_ddr4_cke, c0_ddr4_odt, c0_ddr4_cs_n;
    wire [0:0]  c0_ddr4_ck_t, c0_ddr4_ck_c;
    wire        c0_ddr4_act_n, c0_ddr4_reset_n;
    wire [63:0] c0_ddr4_dq;
    wire [7:0]  c0_ddr4_dqs_t, c0_ddr4_dqs_c, c0_ddr4_dm_dbi_n;

    wire [3:0]   awid;
    wire [31:0]  awaddr;
    wire [7:0]   awlen;
    wire [2:0]   awsize;
    wire [1:0]   awburst;
    wire         awlock;
    wire [3:0]   awcache;
    wire [2:0]   awprot;
    wire [3:0]   awqos;
    wire         awvalid, awready;
    wire [511:0] wdata;
    wire [63:0]  wstrb;
    wire         wlast, wvalid, wready;
    wire [3:0]   bid;
    wire [1:0]   bresp;
    wire         bvalid, bready;
    wire [3:0]   arid;
    wire [31:0]  araddr;
    wire [7:0]   arlen;
    wire [2:0]   arsize;
    wire [1:0]   arburst;
    wire         arlock;
    wire [3:0]   arcache;
    wire [2:0]   arprot;
    wire [3:0]   arqos;
    wire         arvalid, arready;
    wire [511:0] rdata;
    wire [1:0]   rresp;
    wire         rlast, rvalid, rready;

    ddr4_0 u_ddr4 (
        .c0_sys_clk_i            (clk_100m),
        .sys_rst                 (~rst_n),
        .c0_ddr4_aresetn         (mig_aresetn),
        .c0_ddr4_ui_clk          (ui_clk),
        .c0_ddr4_ui_clk_sync_rst (ui_sync_rst),
        .c0_init_calib_complete  (calib_done),
        .c0_ddr4_adr             (c0_ddr4_adr),
        .c0_ddr4_ba              (c0_ddr4_ba),
        .c0_ddr4_bg              (c0_ddr4_bg),
        .c0_ddr4_cke             (c0_ddr4_cke),
        .c0_ddr4_odt             (c0_ddr4_odt),
        .c0_ddr4_cs_n            (c0_ddr4_cs_n),
        .c0_ddr4_ck_t            (c0_ddr4_ck_t),
        .c0_ddr4_ck_c            (c0_ddr4_ck_c),
        .c0_ddr4_act_n           (c0_ddr4_act_n),
        .c0_ddr4_reset_n         (c0_ddr4_reset_n),
        .c0_ddr4_dq              (c0_ddr4_dq),
        .c0_ddr4_dqs_t           (c0_ddr4_dqs_t),
        .c0_ddr4_dqs_c           (c0_ddr4_dqs_c),
        .c0_ddr4_dm_dbi_n        (c0_ddr4_dm_dbi_n),
        .c0_ddr4_s_axi_awid      (awid),
        .c0_ddr4_s_axi_awaddr    (awaddr),
        .c0_ddr4_s_axi_awlen     (awlen),
        .c0_ddr4_s_axi_awsize    (awsize),
        .c0_ddr4_s_axi_awburst   (awburst),
        .c0_ddr4_s_axi_awlock    (awlock),
        .c0_ddr4_s_axi_awcache   (awcache),
        .c0_ddr4_s_axi_awprot    (awprot),
        .c0_ddr4_s_axi_awqos     (awqos),
        .c0_ddr4_s_axi_awvalid   (awvalid),
        .c0_ddr4_s_axi_awready   (awready),
        .c0_ddr4_s_axi_wdata     (wdata),
        .c0_ddr4_s_axi_wstrb     (wstrb),
        .c0_ddr4_s_axi_wlast     (wlast),
        .c0_ddr4_s_axi_wvalid    (wvalid),
        .c0_ddr4_s_axi_wready    (wready),
        .c0_ddr4_s_axi_bid       (bid),
        .c0_ddr4_s_axi_bresp     (bresp),
        .c0_ddr4_s_axi_bvalid    (bvalid),
        .c0_ddr4_s_axi_bready    (bready),
        .c0_ddr4_s_axi_arid      (arid),
        .c0_ddr4_s_axi_araddr    (araddr),
        .c0_ddr4_s_axi_arlen     (arlen),
        .c0_ddr4_s_axi_arsize    (arsize),
        .c0_ddr4_s_axi_arburst   (arburst),
        .c0_ddr4_s_axi_arlock    (arlock),
        .c0_ddr4_s_axi_arcache   (arcache),
        .c0_ddr4_s_axi_arprot    (arprot),
        .c0_ddr4_s_axi_arqos     (arqos),
        .c0_ddr4_s_axi_arvalid   (arvalid),
        .c0_ddr4_s_axi_arready   (arready),
        .c0_ddr4_s_axi_rdata     (rdata),
        .c0_ddr4_s_axi_rresp     (rresp),
        .c0_ddr4_s_axi_rlast     (rlast),
        .c0_ddr4_s_axi_rvalid    (rvalid),
        .c0_ddr4_s_axi_rready    (rready)
    );

    // ---------------- DUT：写引擎 + 槽池 + 描述符 FIFO + 读引擎 ----------------
    reg  [63:0] src_tdata = 0;
    reg  [7:0]  src_tkeep = 0;
    reg         src_tlast = 0;
    reg         src_tvalid = 0;
    wire        src_tready;

    wire         alloc_req, alloc_ok;
    wire [7:0]   alloc_slot;
    wire         wr_reclaim_v, rd_reclaim_v;
    wire [7:0]   wr_reclaim_s, rd_reclaim_s;
    wire [15:0]  free_slots, peak_used;
    wire         wr_desc_v, wr_desc_r;
    wire [95:0]  wr_desc_d;
    wire         desc_empty, desc_full, rd_desc_r;
    wire [95:0]  desc_dout;
    wire [63:0]  out_tdata;
    wire [7:0]   out_tkeep;
    wire         out_tlast, out_tvalid;
    wire         out_tready = 1'b1;
    wire [31:0]  cnt_wr, cnt_bresp, cnt_rd, cnt_rd_err;

    relay17_ddr_wr u_wr (
        .clk(ui_clk), .rstn(eng_rstn),
        .s_tdata(src_tdata), .s_tkeep(src_tkeep), .s_tlast(src_tlast),
        .s_tvalid(src_tvalid), .s_tready(src_tready),
        .tag_run(16'h0001), .tag_txn(16'h0001),
        .alloc_req(alloc_req), .alloc_ok(alloc_ok), .alloc_slot(alloc_slot),
        .reclaim_valid(wr_reclaim_v), .reclaim_slot(wr_reclaim_s),
        .desc_valid(wr_desc_v), .desc_ready(wr_desc_r), .desc_data(wr_desc_d),
        .m_axi_awid(awid), .m_axi_awaddr(awaddr), .m_axi_awlen(awlen),
        .m_axi_awsize(awsize), .m_axi_awburst(awburst), .m_axi_awlock(awlock),
        .m_axi_awcache(awcache), .m_axi_awprot(awprot), .m_axi_awqos(awqos),
        .m_axi_awvalid(awvalid), .m_axi_awready(awready),
        .m_axi_wdata(wdata), .m_axi_wstrb(wstrb), .m_axi_wlast(wlast),
        .m_axi_wvalid(wvalid), .m_axi_wready(wready),
        .m_axi_bid(bid), .m_axi_bresp(bresp), .m_axi_bvalid(bvalid), .m_axi_bready(bready),
        .cnt_frames(cnt_wr), .cnt_drops(), .cnt_bresp_err(cnt_bresp),
        .cnt_bytes(), .cnt_keep_err(), .busy()
    );

    relay17_slot_pool #(.SLOT_COUNT(128), .SLOT_BYTES(2048)) u_pool (
        .clk(ui_clk), .rstn(eng_rstn), .clr_pulse(1'b0),
        .alloc_req(alloc_req), .alloc_ok(alloc_ok), .alloc_slot(alloc_slot),
        .reclaim_valid(wr_reclaim_v), .reclaim_slot(wr_reclaim_s),
        .reclaim_valid_b(rd_reclaim_v), .reclaim_slot_b(rd_reclaim_s),
        .reclaim_ready(),
        .free_slots(free_slots), .peak_used(peak_used),
        .total_frames(), .total_reclaimed()
    );

    xpm_fifo_sync #(
        .FIFO_MEMORY_TYPE("block"), .FIFO_READ_LATENCY(0), .FIFO_WRITE_DEPTH(64),
        .READ_MODE("fwft"), .WRITE_DATA_WIDTH(96), .READ_DATA_WIDTH(96)
    ) u_desc (
        .rst(~eng_rstn), .wr_clk(ui_clk), .wr_en(wr_desc_v & ~desc_full), .din(wr_desc_d),
        .full(desc_full), .wr_rst_busy(), .rd_en(rd_desc_r), .dout(desc_dout),
        .empty(desc_empty), .rd_rst_busy()
    );
    assign wr_desc_r = ~desc_full;

    relay17_ddr_rd u_rd (
        .clk(ui_clk), .rstn(eng_rstn),
        .desc_valid(~desc_empty), .desc_ready(rd_desc_r), .desc_data(desc_dout),
        .start_req(1'b1), .start_ack(),
        .reclaim_valid(rd_reclaim_v), .reclaim_slot(rd_reclaim_s),
        .m_axi_arid(arid), .m_axi_araddr(araddr), .m_axi_arlen(arlen),
        .m_axi_arsize(arsize), .m_axi_arburst(arburst), .m_axi_arlock(arlock),
        .m_axi_arcache(arcache), .m_axi_arprot(arprot), .m_axi_arqos(arqos),
        .m_axi_arvalid(arvalid), .m_axi_arready(arready),
        .m_axi_rdata(rdata), .m_axi_rresp(rresp), .m_axi_rlast(rlast),
        .m_axi_rvalid(rvalid), .m_axi_rready(rready),
        .o_tdata(out_tdata), .o_tkeep(out_tkeep), .o_tlast(out_tlast),
        .o_tvalid(out_tvalid), .o_tready(out_tready),
        .cnt_frames(cnt_rd), .cnt_bytes(), .cnt_err(cnt_rd_err), .busy()
    );

    // ---------------- 观测 ----------------
    integer errors = 0;
    integer tests  = 0;
    integer axi_before_calib = 0;
    integer frames_out = 0;
    integer beats_driven = 0;      // TB 实际被引擎收下的拍数
    reg     w_seen = 0, r_seen = 0, ar_seen = 0;
    integer got_len = 0;
    reg [7:0] exp_buf [0:2047];
    reg [7:0] got_buf [0:2047];
    integer i, k;

    always @(posedge ui_clk) begin
        if (wvalid && wready && !w_seen) begin
            w_seen <= 1'b1;
            $display("WBEAT0 addr=%08h strb=%016h data_lo=%016h", awaddr, wstrb, wdata[63:0]);
        end
        if (rvalid && rready && !r_seen) begin
            r_seen <= 1'b1;
            $display("RBEAT0 data_lo=%016h (want 0807060504030201)", rdata[63:0]);
        end
        if (arvalid && arready && !ar_seen) begin
            ar_seen <= 1'b1;
            $display("ARBEAT0 addr=%08h len=%0d size=%0d burst=%0d", araddr, arlen, arsize, arburst);
        end
        if (src_tvalid && src_tready) beats_driven <= beats_driven + 1;
        if (!calib_done && (awvalid || arvalid)) axi_before_calib <= axi_before_calib + 1;
        if (out_tvalid && out_tready) begin
            // 必须用阻塞赋值：同拍的 8 条 lane 要依次落到连续地址，非阻塞会让
            // 8 次写都落在旧索引上、got_len 每拍只加 1（曾误判为 RTL 缺陷）。
            for (k = 0; k < 8; k = k + 1) begin
                if (out_tkeep[k]) begin
                    got_buf[got_len] = out_tdata[k*8 +: 8];
                    got_len = got_len + 1;
                end
            end
            if (out_tlast) frames_out = frames_out + 1;
        end
    end

    task check;
        input [191:0] name;
        input integer cond;
        begin
            tests = tests + 1;
            if (cond) $display("PASS  %0s", name);
            else begin $display("FAIL  %0s", name); errors = errors + 1; end
        end
    endtask

    initial begin
        $display("==== TB_MIG_PATH START ====");
        rst_n = 0;
        repeat (200) @(posedge clk_100m);
        rst_n = 1;

        i = 0;
        while (!calib_done && i < 4000000) begin @(posedge clk_100m); i = i + 1; end
        check("M1 calibration completed", calib_done);
        check("M2 no AXI transaction before calibration", (axi_before_calib == 0));

        for (i = 0; i < 256; i = i + 1) exp_buf[i] = (i + 7) & 8'hFF;

        // 驱动一帧 256 B（64-bit beat，尾拍高位 lane 约定）
        begin : drive
            integer b, lane, nb;
            b = 0;
            while (b * 8 < 256) begin
                nb = 256 - b*8; if (nb > 8) nb = 8;
                @(posedge ui_clk);
                src_tdata <= 64'd0;
                src_tkeep <= 8'd0;
                for (lane = 0; lane < nb; lane = lane + 1) begin
                    src_tdata[(8-nb+lane)*8 +: 8] <= exp_buf[b*8 + lane];
                    src_tkeep[8-nb+lane] <= 1'b1;
                end
                src_tlast  <= ((b+1)*8 >= 256);
                src_tvalid <= 1'b1;
                // 引擎每 8 拍要离开 S_ACC 去写 DDR，s_tready 会拉低；必须等接收
                @(posedge ui_clk);
                while (!src_tready) @(posedge ui_clk);
                src_tvalid <= 1'b0;
                b = b + 1;
            end
            src_tlast <= 1'b0;
        end

        repeat (20000) @(posedge ui_clk);
        check("M3 frame written to DDR", (cnt_wr == 1));
        check("M4 no BRESP error", (cnt_bresp == 0));

        repeat (20000) @(posedge ui_clk);
        check("M5 frame read back", (frames_out == 1));
        begin : cmp
            integer j, ok;
            ok = 1;
            if (got_len != 256) ok = 0;
            for (j = 0; j < 256; j = j + 1) begin
                if (got_buf[j] !== exp_buf[j]) begin
                    if (ok) $display("M6_DIAG first_mismatch j=%0d got=%02h want=%02h got_len=%0d", j, got_buf[j], exp_buf[j], got_len);
                    ok = 0;
                end
            end
            if (got_len != 256) $display("M6_DIAG got_len=%0d (want 256)", got_len);
            $display("M6_DIAG beats_driven=%0d desc_bytes=%0d frames_out=%0d",
                     beats_driven, u_wr.frame_bytes, frames_out);
            check("M6 payload byte-exact", ok);
        end
        check("M7 slot returned", (free_slots == 16'd128));

        $display("==== TB_MIG_PATH DONE tests=%0d errors=%0d ====", tests, errors);
        if (errors == 0) $display("TB_MIG_RESULT: PASS"); else $display("TB_MIG_RESULT: FAIL");
        $finish;
    end

    initial begin
        #400000000;   // 400 ms 看门狗
        $display("TB_MIG_TIMEOUT calib=%b axi_before_calib=%0d", calib_done, axi_before_calib);
        $display("TB_MIG_RESULT: FAIL");
        $finish;
    end

endmodule
