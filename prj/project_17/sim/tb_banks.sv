`timescale 1ps/1ps
module tb_banks;
    reg reset=1,clear_overflow=0,wclk=0,rclk=0;
    always #3200 wclk = ~wclk;
    always #1667 rclk = ~rclk;
    reg [63:0] wdata;
    reg wvalid=0,wlast=0,waccept=0,ren=0,release_slot=0;
    reg [59:0] wmeta;
    reg [7:0] rindex;
    wire [59:0] rmeta;
    wire wready,overflow,rvalid;
    wire [7:0] wused;
    wire [63:0] rdata;
    frame_slots #(.SLOT_LOG2(7),.META_WIDTH(60),.UI_BANKED(1)) dut(.*);
    function automatic [63:0] signature(input int id, input int pos);
        signature={16'h4d47,id[15:0],pos[15:0],~id[7:0],~pos[7:0]};
    endfunction
    task automatic fill(input int id);
        for (int k=0;k<256;k++) begin
            @(negedge wclk);
            if(wready!==1'b1) $fatal(1,"full early %d word %d",id,k);
            wdata=signature(id,k);
            wvalid=1; wlast=(k==255); waccept=wlast; wmeta=id;
        end
    endtask
    task automatic drain(input int id);
        wait(rvalid);
        if(rmeta!==id) $fatal(1,"order %d got %h",id,rmeta);
        for (int k=0;k<256;k++) begin
            @(negedge rclk);
            rindex=k;ren=1;
            @(negedge rclk);
            ren=0;
            repeat(4) @(negedge rclk);
            if(rdata!==signature(id,k)) $fatal(1,"slot %d word %d got %h",id,k,rdata);
        end
        release_slot=1;
        @(negedge rclk);
        release_slot=0;
    endtask
    initial begin
        #180000 reset=0;
        repeat (80) @(negedge wclk);
        for(int round=0;round<2;round++) begin
            for (int i=0;i<128;i++) fill(i+round*128);
            @(negedge wclk);
            if (wused!==128 || wready!==0 || overflow!==0) $fatal(1,"bad full");
            wdata=0;wmeta='1;wlast=1;wvalid=1;waccept=1;
            @(negedge wclk);
            wlast=0;wvalid=0;waccept=0;
            if(overflow!==1 || wused!==128) $fatal(1,"overflow missing");
            for(int i=0;i<128;i++) drain(i+round*128);
            repeat(20) @(negedge wclk);
            if(wused!==0 || rvalid!==0 || wready!==1) $fatal(1,"drain failed");
            clear_overflow=1;
            @(negedge wclk);clear_overflow=0;
        end
        $display("PRJ17_BANKS_PASS slots=128 banks=8 rounds=2 rejected=2 checked_words=65536 bytes=524288 released=256 free=128");
        $finish;
    end
    initial begin #(4ms); $fatal(1,"bank timeout"); end
endmodule
