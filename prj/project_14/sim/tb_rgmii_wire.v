`timescale 1ns/1ps
module tb_rgmii_wire;
    reg ref_clk=0, rxc=0, rst=1, cfg_clk=0, rxc_run=1;
    reg [2:0] cfg_command = 0;
    reg [44:0] cfg_taps = 0;
    wire [31:0] cfg_status;
    wire [44:0] tap_before, tap_after, tap_default;
    real edge_offset = 1.25;
    reg verify_patterns = 1;
    integer frame_length = 60;
    always #5 cfg_clk = ~cfg_clk;
    always #1.666 ref_clk = ~ref_clk;
    always #4 if (rxc_run) rxc = ~rxc;
    reg [3:0] rxd = 0;
    reg rx_ctl = 0;
    wire txc, tx_ctl, mac_clk, rx_dv, rx_err;
    wire [3:0] txd;
    wire [7:0] rx_byte, m_data;
    wire m_valid, m_last, m_bad, bad_fcs, bad_frame;
    reg [7:0] tx_byte=0;
    reg tx_enable=0, tx_error=0;
    rgmii_if dut(
        .clk_ref300(ref_clk), .ref_locked(!rst), .rst(rst), .rst_mac(rst),
        .rgmii_rxc(rxc), .rgmii_rxd(rxd), .rgmii_rx_ctl(rx_ctl),
        .rgmii_txc(txc), .rgmii_txd(txd), .rgmii_tx_ctl(tx_ctl),
        .gmii_clk(mac_clk), .gmii_rxd(rx_byte), .gmii_rx_dv(rx_dv), .gmii_rx_er(rx_err),
        .gmii_txd(tx_byte), .gmii_tx_en(tx_enable), .gmii_tx_er(tx_error),
        .rx_rise(), .rx_fall(), .cfg_clk(cfg_clk),
        .cfg_command(cfg_command), .cfg_taps(cfg_taps), .cfg_status(cfg_status),
        .tap_before(tap_before), .tap_after(tap_after), .tap_default(tap_default)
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
            @(negedge rxc); #(edge_offset); rxd = data[3:0]; rx_ctl = dv;
            @(posedge rxc); #(edge_offset); rxd = data[7:4]; rx_ctl = dv ^ er;
        end
    endtask

    task drive_frame(input integer error_case);
        integer i;
        reg [31:0] fcs;
        begin
            repeat (7) drive_symbol(8'h55,1,0);
            drive_symbol(8'hD5,1,0);
            fcs = 32'hFFFFFFFF;
            for (i=0; i<frame_length; i=i+1) begin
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
            if (verify_patterns && !m_bad && m_data !== test_byte(idx))
                $fatal(1,"RX byte %0d got %02h expected %02h",idx,m_data,test_byte(idx));
            if (m_last) begin
                if (m_bad) bad = bad + 1;
                else begin
                    if (idx != frame_length-1) $fatal(1,"RX frame length %0d",idx+1);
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

    task request(input [1:0] op, input [44:0] taps, input [3:0] expected_error);
        reg [7:0] old_sequence;
        begin
            @(negedge cfg_clk);
            old_sequence = cfg_status[15:8];
            cfg_taps = taps;
            cfg_command = {op, ~cfg_command[0]};
            wait (cfg_status[15:8] != old_sequence);
            if (cfg_status[3:0] !== expected_error || cfg_status[5])
                $fatal(1,"operation=%0d status=%08h expected_error=%0d",
                    op, cfg_status, expected_error);
        end
    endtask

    reg [44:0] initial_taps, target;
    integer lane;
    initial begin
        repeat (32) @(negedge rxc);
        rst = 0;
        wait (cfg_status[7:4] == 4'b1101);
        initial_taps = tap_default;
        request(1, 0, 0);
        if (tap_after !== initial_taps) $fatal(1,"startup readback %h/%h",tap_after,initial_taps);

        repeat (8) drive_symbol(0,0,0);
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

        request(2, 0, 3);
        target = initial_taps;
        for (lane=0; lane<5; lane=lane+1)
            target[lane*9+:9] = initial_taps[lane*9+:9] - (9'd13 + lane);
        request(2, target, 0);
        if (tap_before !== initial_taps || tap_after !== target)
            $fatal(1,"multi-step load before=%h after=%h wanted=%h",tap_before,tap_after,target);
        request(2, target, 0);
        if (tap_before !== target || tap_after !== target) $fatal(1,"repeat load");
        request(3, 0, 0);
        if (tap_before !== target || tap_after !== initial_taps || tap_default !== initial_taps)
            $fatal(1,"restored before=%h after=%h default=%h expected=%h",
                tap_before,tap_after,tap_default,initial_taps);
        if (good != 1 || bad != 2 || rx_dv || rx_err) $fatal(1,"unexpected frame during calibration");

        edge_offset = 0.35;
        frame_length = 1242;
        drive_frame(0);
        edge_offset = 1.80;
        frame_length = 1514;
        drive_frame(0);
        if (good != 3 || bad != 2) $fatal(1,"timing points / long frames %0d %0d",good,bad);

        check_tx(8'h00,0,0);
        for (integer i=0; i<256; i=i+1) check_tx(i[7:0],1,0);
        check_tx(8'h6D,1,1);
        check_tx(8'h00,0,0);

        // Inject a missing RX-domain stop acknowledgement with RXC still
        // running. The host must get an explicit timeout and no tap change.
        force dut.stopped_sync = 0;
        request(1, 0, 2);
        release dut.stopped_sync;
        repeat (32) @(posedge cfg_clk);
        request(1, 0, 0);
        if (tap_after !== initial_taps) $fatal(1,"timeout changed tap codes");

        rxc_run = 0;
        repeat (270) @(posedge cfg_clk);
        request(1, 0, 1);
        rxc_run = 1;
        repeat (32) @(posedge cfg_clk);
        request(1, 0, 0);

        // Past the modeled capture window, the launch no longer meets
        // the expected DDR association. Keep this as a negative control.
        verify_patterns = 0;
        frame_length = 60;
        edge_offset = 3.65;
        drive_frame(0);
        if (good != 3) $fatal(1,"off-window input was admitted");

        $display("TEST_PASS RGMII startup=%h before=%h after=%h",initial_taps,tap_before,tap_after);
        $finish;
    end
    initial begin
        #300000;
        $fatal(1,"RGMII timeout status=%08h state=%d",cfg_status,dut.state);
    end
endmodule
