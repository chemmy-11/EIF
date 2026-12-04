`timescale 1ns/1ps
module tb_rgmii_wire;
    reg ref_clk=0, rxc=0, rst=1;
    always #1.666 ref_clk = ~ref_clk;
    always #4 rxc = ~rxc;
    reg [3:0] rxd = 0;
    reg rx_ctl = 0;
    wire txc, tx_ctl, mac_clk, rx_dv, rx_err, rdy, locked;
    wire [3:0] txd;
    wire [7:0] rx_byte, m_data;
    wire m_valid, m_last, m_bad, bad_fcs, bad_frame;
    reg [7:0] tx_byte=0;
    reg tx_enable=0, tx_error=0;
    rgmii_if dut(
        .clk_ref300(ref_clk), .rst(rst),
        .rgmii_rxc(rxc), .rgmii_rxd(rxd), .rgmii_rx_ctl(rx_ctl),
        .rgmii_txc(txc), .rgmii_txd(txd), .rgmii_tx_ctl(tx_ctl),
        .gmii_clk(mac_clk), .gmii_rxd(rx_byte), .gmii_rx_dv(rx_dv), .gmii_rx_er(rx_err),
        .gmii_txd(tx_byte), .gmii_tx_en(tx_enable), .gmii_tx_er(tx_error),
        .idelay_rdy(rdy), .mmcm_locked(locked)
    );
    prj14_mac mac(
        .clk(mac_clk), .rst(rst), .gmii_rxd(rx_byte), .gmii_rx_dv(rx_dv), .gmii_rx_er(rx_err),
        .rx_tdata(m_data), .rx_tvalid(m_valid), .rx_tlast(m_last), .rx_tuser(m_bad),
        .tx_tdata(8'd0), .tx_tvalid(1'b0), .tx_tlast(1'b0), .tx_tuser(1'b0),
        .cfg_rx_enable(1'b1), .cfg_tx_enable(1'b1),
        .rx_error_bad_fcs(bad_fcs), .rx_error_bad_frame(bad_frame)
    );

    function [7:0] test_byte(input integer i);
        test_byte = 8'hA5 ^ (i * 37);
    endfunction
    function [31:0] crc_step(input [31:0] old_crc, input [7:0] byte_value);
        reg [31:0] c;
        integer bit_index;
        begin
            c = old_crc ^ byte_value;
            for (bit_index=0; bit_index<8; bit_index=bit_index+1)
                c = c[0] ? (c >> 1) ^ 32'hEDB88320 : (c >> 1);
            crc_step = c;
        end
    endfunction

    task drive_symbol(input [7:0] data, input dv, input er);
        begin
            @(posedge rxc); #0.75; rxd = data[3:0]; rx_ctl = dv;
            @(negedge rxc); #0.75; rxd = data[7:4]; rx_ctl = dv ^ er;
        end
    endtask

    task drive_frame(input integer error_case);
        integer i;
        reg [31:0] fcs;
        begin
            repeat (7) drive_symbol(8'h55,1,0);
            drive_symbol(8'hD5,1,0);
            fcs = 32'hFFFFFFFF;
            for (i=0; i<60; i=i+1) begin
                drive_symbol(test_byte(i),1,error_case == 1 && i == 25);
                fcs = crc_step(fcs,test_byte(i));
            end
            fcs = ~fcs ^ (error_case == 2 ? 32'h01 : 32'h00);
            for (i=0; i<4; i=i+1) drive_symbol(fcs[i*8+:8],1,0);
            repeat (20) drive_symbol(0,0,0);
        end
    endtask

    integer good=0, bad=0, fcs_fail=0, phy_error=0, idx=0;
    always @(negedge mac_clk) begin
        if (bad_fcs) fcs_fail = fcs_fail + 1;
        if (rx_dv && rx_err) phy_error = phy_error + 1;
        if (m_valid) begin
            if (!m_bad && m_data !== test_byte(idx))
                $fatal(1,"RX byte %0d got %02h expected %02h",idx,m_data,test_byte(idx));
            if (m_last) begin
                if (m_bad) bad = bad + 1;
                else begin
                    if (idx != 59) $fatal(1,"RX frame length %0d",idx+1);
                    good = good + 1;
                end
                idx = 0;
            end else idx = idx + 1;
        end
    end

    task check_tx(input [7:0] data, input en, input er);
        reg [3:0] low_part, high_part;
        reg low_ctl, high_ctl;
        begin
            @(negedge mac_clk);
            tx_byte = data; tx_enable = en; tx_error = er;
            @(posedge txc); #0.25; low_part = txd; low_ctl = tx_ctl;
            @(negedge txc); #0.25; high_part = txd; high_ctl = tx_ctl;
            if ({high_part,low_part,high_ctl,low_ctl} !== {data,(en ^ er),en})
                $fatal(1,"TX symbol data=%02h/%02h ctl=%b%b/%b%b",
                    {high_part,low_part}, data, low_ctl, high_ctl, en, en^er);
        end
    endtask

    initial begin
        repeat (32) @(negedge rxc);
        rst = 0;
        wait (locked && rdy);
        repeat (8) drive_symbol(8'h00,0,0);
        if (rx_dv !== 0 || rx_err !== 0) $fatal(1,"RX idle");
        drive_frame(0);
        if (good != 1 || bad != 0 || fcs_fail != 0 || phy_error != 0)
            $fatal(1,"RX normal good=%0d bad=%0d fcs=%0d phy=%0d",good,bad,fcs_fail,phy_error);
        drive_frame(1);
        if (good != 1 || bad != 1 || fcs_fail != 0 || phy_error != 1)
            $fatal(1,"RX PHY error good=%0d bad=%0d fcs=%0d phy=%0d",good,bad,fcs_fail,phy_error);
        drive_frame(2);
        if (good != 1 || bad != 2 || fcs_fail != 1 || phy_error != 1)
            $fatal(1,"RX FCS error good=%0d bad=%0d fcs=%0d phy=%0d",good,bad,fcs_fail,phy_error);
        check_tx(8'h00,0,0);
        for (integer i=0; i<256; i=i+1) check_tx(i[7:0],1,0);
        check_tx(8'h6D,1,1);
        check_tx(8'h00,0,0);
        $display("TEST_PASS RGMII: valid FCS=1 PHY rejected=1 bad FCS rejected=1 TX all bytes and controls");
        $finish;
    end
    initial begin
        #200000;
        $fatal(1,"RGMII timeout locked=%b idelay_rdy=%b",locked,rdy);
    end
endmodule
