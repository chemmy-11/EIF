`timescale 1ns/1ps
// =============================================================================
// tb_p2_probe.v — prj14_p2_classify 逐拍探针（只测量，不判定）
// 目的：确定 pos 与实际输入字节索引的对应关系，以及 emit_now/len_known 何时成立。
// 送一帧 ip_len=28 的合法 IPv4/UDP 帧，打印前 30 个输入拍。
// =============================================================================
module tb_p2_probe;

    reg clk = 1'b0;
    always #4.0 clk = ~clk;
    reg rst = 1'b1;

    localparam [31:0] LOCAL_IP   = 32'h0A0A000B;
    localparam [15:0] LOCAL_PORT = 16'd47001;

    reg  [7:0] s_tdata;
    reg        s_tvalid, s_tlast, s_tuser;
    wire [7:0] m_tdata;
    wire       m_tvalid, m_tlast, m_ok;
    wire [11:0] m_len;
    wire [15:0] keep_frames, drop_frames, drop_trunc, drop_filter;

    prj14_p2_classify #(.MAX_PAYLOAD(2048), .UDP_PROTO(8'd17)) u_dut (
        .clk(clk), .rst(rst), .enable(1'b1),
        .cfg_dst_mac(48'h020000000A01), .cfg_local_ip(LOCAL_IP), .cfg_local_port(LOCAL_PORT), .cfg_ethertype(16'h0800),
        .s_tdata(s_tdata), .s_tvalid(s_tvalid), .s_tlast(s_tlast), .s_tuser(s_tuser),
        .m_tdata(m_tdata), .m_tvalid(m_tvalid), .m_tlast(m_tlast), .m_ok(m_ok), .m_len(m_len),
        .keep_frames(keep_frames), .drop_frames(drop_frames),
        .drop_trunc(drop_trunc), .drop_filter(drop_filter)
    );

    reg [7:0] fbuf [0:63];
    integer   flen, iplen, i, n;

    task build28;
        begin
            for (i = 0; i < 14; i = i + 1) fbuf[i] = 8'h00;
            fbuf[0]=8'h02; fbuf[5]=8'h01;
            fbuf[12]=8'h08; fbuf[13]=8'h00;
            iplen = 28;
            fbuf[14] = 8'h45;                 // ver 4, ihl 5
            fbuf[15] = 8'h00;
            fbuf[16] = 8'h00; fbuf[17] = 8'h1C;   // 28
            fbuf[18] = 8'h12; fbuf[19] = 8'h34;
            fbuf[20] = 8'h00; fbuf[21] = 8'h00;
            fbuf[22] = 8'd64;
            fbuf[23] = 8'd17;
            fbuf[24] = 8'h00; fbuf[25] = 8'h00;
            fbuf[26]=8'h0A; fbuf[27]=8'h0A; fbuf[28]=8'h00; fbuf[29]=8'h01;
            fbuf[30]=8'h0A; fbuf[31]=8'h0A; fbuf[32]=8'h00; fbuf[33]=8'h0B;
            n = 34;
            fbuf[n]=8'hB7; fbuf[n+1]=8'h79;
            fbuf[n+2]=8'hB7; fbuf[n+3]=8'h79;     // dst port 47001
            fbuf[n+4]=8'h00; fbuf[n+5]=8'h08;
            fbuf[n+6]=8'h00; fbuf[n+7]=8'h00;
            flen = 14 + iplen;
        end
    endtask

    reg feeding = 1'b0;
    reg [15:0] sidx = 16'd0;
    reg [15:0] slen = 16'd0;

    always @* begin
        s_tvalid = feeding;
        s_tdata  = fbuf[sidx];
        s_tlast  = feeding && (sidx == slen - 16'd1);
        s_tuser  = 1'b0;
    end

    always @(posedge clk) begin
        if (feeding) begin
            if (sidx == slen - 16'd1) feeding <= 1'b0;
            else                      sidx    <= sidx + 16'd1;
        end
    end

    integer cyc = 0;
    always @(posedge clk) begin
        if (feeding && cyc < 40) begin
            $display("c=%0d sidx=%0d sd=%02X pos=%0d emit_now=%b cnt=%0d lenk=%b iplen=%0d q=%02X qv=%b",
                     cyc, sidx, s_tdata, u_dut.pos, u_dut.emit_now, u_dut.emit_cnt,
                     u_dut.len_known, u_dut.ip_len, m_tdata, m_tvalid);
            cyc <= cyc + 1;
        end
        // 帧尾附近把 E 系列判据全部打出来
        if (feeding && u_dut.pos >= 16'd36) begin
            $display("  ~pos=%0d e=%b%b%b%b%b%b%b udp_off=%0d port=%04X ipacc=%08X lenm=%b hdr=%b oknow=%b tlast=%b",
                     u_dut.pos, u_dut.e1_ok, u_dut.e2_ok, u_dut.e3_ok, u_dut.e4_ok,
                     u_dut.e5_ok, u_dut.e6_ok, u_dut.e7_ok, u_dut.udp_off,
                     u_dut.port_acc, u_dut.ip_acc, u_dut.len_match, u_dut.hdr_all_ok,
                     u_dut.ok_now, s_tlast);
        end
    end

    initial begin
        build28;
        slen = flen[15:0];
        repeat (8) @(posedge clk);
        rst = 1'b0;
        repeat (4) @(posedge clk);
        feeding = 1'b1;
        repeat (120) @(posedge clk);
        $display("PROBE_DONE keep=%0d drop=%0d trunc=%0d filter=%0d",
                 keep_frames, drop_frames, drop_trunc, drop_filter);
        $finish;
    end

endmodule
