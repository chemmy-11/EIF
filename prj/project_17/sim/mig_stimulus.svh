  // Same MIG port map, relay RTL and clocks for fast AXI and vendor DDR4.
  wire reset_pb=sys_rst, clk_init=sys_clk_i;
  reg clk_mac=0, clk_a=0, clk_b=0, clk_c=0, freeze_ge=0;
  always #4000 if(!freeze_ge) clk_mac=~clk_mac;
  always #3200 clk_a=~clk_a;
  initial begin #570; forever #3200 clk_b=~clk_b; end
  initial begin #1500; forever #3200 clk_c=~clk_c; end
  wire ui_clk,ui_reset,calibrated;
  wire a_ch_up=1, b_ch_up=1, c_ch_up=1;
  assign c0_init_calib_complete=calibrated;
  assign c0_data_compare_error=0;
  reg [7:0] gmii_rx=0;
  reg gmii_dv=0;
  wire gmii_rx_err=0;
  wire gmii_en,gmii_tx_err;
  wire [7:0] gmii_tx;
  reg host_start=0;
  reg [127:0] host_command=0;
  wire host_busy,host_done,host_ready;
  wire [511:0] host_response;
  reg [63:0] a_rx_tdata=0;
  reg [7:0] a_rx_tkeep=0;
  reg a_rx_tvalid=0,a_rx_tlast=0,b_tx_tready=1;
  wire a_tx_tready=1,c_tx_tready=1;
  wire [63:0] a_tx_tdata,b_tx_tdata,c_tx_tdata;
  wire [7:0] a_tx_tkeep,b_tx_tkeep,c_tx_tkeep;
  wire a_tx_tvalid,a_tx_tlast,b_tx_tvalid,b_tx_tlast,c_tx_tvalid,c_tx_tlast;
  reg inject=0;
  reg [63:0] direct_data=0;
  reg [7:0] direct_keep=0;
  reg direct_valid=0,direct_last=0;
  // One registered beat per successful TX handshake models a lossless
  // external L2 at its actual interface rate, with distinct GT clock phases.
  reg [63:0] loop_bc=0,loop_cb=0;
  reg [7:0] keep_bc=0,keep_cb=0;
  reg last_bc=0,last_cb=0,v_bc=0,v_cb=0;
  always @(posedge clk_b) begin
      v_bc<=b_tx_tvalid && b_tx_tready;
      {last_bc,keep_bc,loop_bc}<={b_tx_tlast,b_tx_tkeep,b_tx_tdata};
  end
  always @(posedge clk_c) begin
      v_cb<=c_tx_tvalid && c_tx_tready;
      {last_cb,keep_cb,loop_cb}<={c_tx_tlast,c_tx_tkeep,c_tx_tdata};
  end
  wire [63:0] b_rx_tdata=loop_cb,c_rx_tdata=inject ? direct_data:loop_bc;
  wire [7:0] b_rx_tkeep=keep_cb,c_rx_tkeep=inject ? direct_keep:keep_bc;
  wire b_rx_tvalid=v_cb,b_rx_tlast=last_cb,c_rx_tvalid=inject?direct_valid:v_bc,c_rx_tlast=inject?direct_last:last_bc;
  `include "mig_binding.svh"
  `include "fixture_path.svh"
  reg [7:0] opt [0:70800], ge [0:73000], ack [0:79], ack_eth [0:105];
  reg [15:0] lengths [0:58];
  int af=0,beats=0,offset=0,nin=0,idx=0;
  int mac_index=0,mac_frame=0,mac_pos=0,ack_in=0,ack_out=0;
  int aw_cnt=0,b_cnt=0,ar_cnt=0,r_cnt=0,precal=0,peak_in=0,lg,mg,pl;
  reg checking=0, mac_was_on=0;
  int first_commit=0;
  reg [72:0] held;
  reg held_valid=0;
  always @(posedge ui_clk) begin
      if (!calibrated && (awvalid===1 || arvalid===1 || wvalid===1)) begin
          precal++;
          $fatal(1,"transaction before calibration");
      end
      if (awvalid && awready) aw_cnt++;
      if (bvalid && bready) begin
          b_cnt++;
          if (bresp!==0) $fatal(1,"bad B");
      end
      if (arvalid && arready) ar_cnt++;
      if (rvalid && rready) begin
          if (rresp!==0) $fatal(1,"bad R");
          if (rlast) r_cnt++;
      end
      if (checking && retired>af) $fatal(1,"early slot return retired=%d TLAST=%d",retired,af);
  end
  always @(posedge clk_a) begin
      if (ingress_used>peak_in) peak_in=ingress_used;
      if (a_tx_tvalid) begin
          if (a_tx_tkeep!==255 || a_tx_tlast!==(ack_out==72)) $fatal(1,"reverse A envelope");
          for (int k=0;k<8;k++) begin
              if (a_tx_tdata[k*8+:8]!==ack[ack_out]) $fatal(1,"reverse A content");
              ack_out++;
          end
      end
  end
  always @(posedge clk_c) if (c_tx_tvalid) begin
      if (c_tx_tkeep!==255 || c_tx_tlast!==(ack_in==72)) $fatal(1,"reverse C envelope");
      for (int k=0;k<8;k++) begin
          if (c_tx_tdata[k*8+:8]!==ack[ack_in]) $fatal(1,"reverse C content");
          ack_in++;
      end
  end
  always @(posedge clk_b) begin
      if (held_valid && (!b_tx_tvalid || {b_tx_tlast,b_tx_tkeep,b_tx_tdata}!==held))
          $fatal(1,"beat changed under stall");
      held_valid=b_tx_tvalid && !b_tx_tready;
      held={b_tx_tlast,b_tx_tkeep,b_tx_tdata};
      if (checking && b_tx_tvalid && b_tx_tready) begin
          if (af==1) first_commit=committed;
          if (af>58 || !b_tx_tkeep) $fatal(1,"extra frame");
          beats++;
          if (b_tx_tkeep !== (8'hff << ((lengths[af]-idx<8)?8-lengths[af]+idx:0)))
              $fatal(1,"tail mask on frame %d",af);
          for (int k=0;k<8;k++) if (b_tx_tkeep[k]) begin
              if (b_tx_tdata[k*8+:8] !== opt[offset])
                  $fatal(1,"SFPB frame=%d byte=%d expected=%h got=%h",af,idx,opt[offset],b_tx_tdata[k*8+:8]);
              $fwrite(lg,"%02x",b_tx_tdata[k*8+:8]);
              offset++; idx++;
          end
          if (b_tx_tlast!==(idx==lengths[af])) $fatal(1,"SFPB last/length mismatch");
          if (b_tx_tlast) begin
              $fwrite(lg,"\n");
              af++; idx=0;
          end
      end
  end
  always @(posedge clk_mac) if (!reset_pb && checking) begin
      if (gmii_tx_err) $fatal(1,"MAC error");
      if (gmii_en) begin
          if (gmii_tx!==ge[mac_pos]) $fatal(1,"GMII frame=%d byte=%d expected=%h got=%h",mac_frame,mac_index,ge[mac_pos],gmii_tx);
          $fwrite(mg,"%02x",gmii_tx);
          mac_pos++; mac_index++;
      end else if (mac_was_on) begin
          if (mac_index!=lengths[mac_frame]+26) $fatal(1,"GE1 FCS boundary %d",mac_index);
          $fwrite(mg,"\n");
          mac_frame++;mac_index=0;
      end
      mac_was_on=gmii_en;
  end
  task automatic issue(input [31:0] op,a,b,c,code);
      wait(!host_busy);
      @(negedge clk_init);
      host_command={c,b,a,op};
      host_start=1;
      @(negedge clk_init);
      host_start=0;
      wait(host_done);
      @(negedge clk_init);
      $fdisplay(pl,"%032h %0128h",host_command,host_response);
      if (host_response[31:0]!==code || host_response[127:96]!==156250000 ||
          host_response[95:32]>=tick)
          $fatal(1,"bad PL response op=%h code=%d got=%h tick=%d",op,code,host_response,tick);
      if (op==2 && !code && host_response[159:128]!==1) $fatal(1,"OPEN state");
      if ((op==3 || op==4 || op[7:0]==1) && host_response[159:128]!==0) $fatal(1,"close state");
  endtask
  task automatic send_a(input int f);
      int n;
      for (int j=0;j<lengths[f];j+=8) begin
          @(negedge clk_a);
          n=lengths[f]-j;
          if (n>8) n=8;
          a_rx_tvalid=1;a_rx_tlast=j+n==lengths[f];a_rx_tkeep=8'hff<<(8-n);
          a_rx_tdata=64'ha5a5a5a5a5a5a5a5;
          for (int k=0;k<n;k++) begin a_rx_tdata[(k+8-n)*8+:8]=opt[nin]; nin++; end
      end
      @(negedge clk_a);a_rx_tvalid=0;a_rx_tlast=0;
  endtask
  task automatic reverse;
      for (int i=0;i<106;i++) begin
          @(negedge clk_mac);gmii_dv=1;gmii_rx=ack_eth[i];
      end
      @(negedge clk_mac);gmii_dv=0;
      repeat(350) @(negedge clk_mac);
      if(ack_frames!==1) $fatal(1,"ACK geo=%d b_ret=%d bad_ack=%d bad_return=%d",ack_c_frames,ack_frames,logic_path.bad_ack,logic_path.bad_return);

      if (ack_in!=80 || ack_out!=80 || ack_c_frames!=1 || starts) $fatal(1,"ACK missing");
      $display("R3_REVERSE_PASS G2=closed GE1_RX=106 SFPC_TX=80 SFPB_RX=80 SFPA_TX=80");
  endtask
  task automatic direct;
      inject=1;
      for (int i=0;i<10;i++) begin
          @(negedge clk_c);direct_valid=1;direct_last=i==9;direct_keep='1;
          for (int k=0;k<8;k++) direct_data[k*8+:8]=ack[i*8+k];
      end
      @(negedge clk_c);direct_valid=0;inject=0;
  endtask
  initial begin
    $readmemh({fixture_directory,"/optical_expected.hex"},opt);
    $readmemh({fixture_directory,"/optical_lengths.hex"},lengths);
    $readmemh({fixture_directory,"/gmii_expected.hex"},ge);
    $readmemh({fixture_directory,"/ack_ipv4.hex"},ack);
    $readmemh({fixture_directory,"/ack_gmii.hex"},ack_eth);
    lg=$fopen("observed_b.hex","w");mg=$fopen("observed_mac.hex","w");pl=$fopen("actual_pl.txt","w");
    wait(calibrated && host_ready);
    repeat(160) @(negedge clk_init);
    $display("R2_CALIBRATED t=%0t pre_cal_axi=%d",$time,precal);
    issue(5,0,0,0,0);
    if(host_response[223:192]!==128 || host_response[287:256]!==3) $fatal(1,"DDR admission");
    issue('h405,0,0,0,0);
    if(host_response[223:192]!==128 || host_response[287:256]!==3) $fatal(1,"OUT admission");
    issue('h201,4,58,70176,0);
    issue(2,2,0,0,2);
    reverse;
    checking=1;
    send_a(0);wait(committed==1);
    repeat(375) @(negedge clk_b);
    if(starts || ar_cnt || occupancy!=1) $fatal(1,"short hold");
    $display("R2_SHORT_HOLD ns=2400 occupancy=1 reads=0 starts=0");
    for(int j=1;j<59;j++) send_a(j);
    wait(committed==59);
    repeat(18750) @(negedge clk_b);
    if(occupancy!==59 || starts || ar_cnt || b_cnt!=59 || faults!==0) $fatal(1,"59 resident");
    $display("R2_CLOSED hold_us=120 META=1 DATA=58 occupancy=%0d AW=%0d B=%0d AR=%0d starts=%0d peak_ingress=%0d",occupancy,aw_cnt,b_cnt,ar_cnt,starts,peak_in);
    @(negedge clk_mac);freeze_ge=1;
    b_tx_tready=0;
    issue('h102,2,0,0,0);
    wait(b_tx_tvalid);
    repeat(180) @(negedge clk_b);
    if(retired!==0 || occupancy!==59 || af!=0) $fatal(1,"pre-first return");
    $display("R2_STALL_FIRST free=%0d valid=1 ready=0 retired=0",128-occupancy);
    b_tx_tready=1;
    do @(negedge clk_b); while (!(b_tx_tvalid && b_tx_tlast));
    b_tx_tready=0;
    repeat(180) @(negedge clk_b);
    if(retired!==0 || occupancy!==59 || af!=0) $fatal(1,"pre-last return");
    $display("R2_STALL_LAST free=%0d valid=1 last=1 ready=0 retired=0",128-occupancy);
    b_tx_tready=1;
    wait(retired==1);
    issue(3,0,0,0,0);
    if(af!=1 || occupancy!=58) $fatal(1,"META scope");
    issue(2,2,0,0,0);
    wait(retired==59);
    issue(3,0,0,0,0);
    wait(accepted_c==59);
    repeat(80) @(negedge clk_b);
    issue('h405,0,0,0,0);
    if(host_response[223:192]!==69 || host_response[255:224]!==59) $fatal(1,"OUT reservation or peak");
    if(af!=59 || beats!=8836 || occupancy!==0 || starts!=59 || faults!==0 ||
       aw_cnt!=59 || b_cnt!=59 || ar_cnt!=59 || r_cnt!=59 || rejected_a || rejected_c ||
       sent_mac!=0 || out_used!=59 || out_peak!=59 || logic_path.rejected!=0)
       $fatal(1,"accounting mismatch");
    $display("R2_OPEN frames=%0d beats=%0d B=%0d AR=%0d RLAST=%0d retired=%0d free=128 outlet=%0d peak=%0d faults=%h",af,beats,b_cnt,ar_cnt,r_cnt,retired,out_used,out_peak,faults);
    $fclose(lg);
    freeze_ge=0;
`ifdef PRJ17_FAST_TEST
    wait(mac_frame==59);
    repeat(100) @(negedge clk_mac);
    issue('h405,0,0,0,0);
    if(host_response[223:192]!==128 || host_response[255:224]!==59 ||
        out_used!=0 || sent_mac!=59 || faults!==0 || rejected_c!=0 || af!=59) $fatal(1,"GE1 drop");
    $display("R3_GE1_PASS frames=%d bytes=%d FCS=59 peak=59 errors=0",mac_frame,mac_pos);
    $fclose(mg);
    issue(4,0,0,0,0);
    if(occupancy || committed || retired || starts || remaining) $fatal(1,"unclean reset");
    $readmemh({fixture_directory,"/short_ip.hex"},opt);
    $readmemh({fixture_directory,"/short_lengths.hex"},lengths);
    $readmemh({fixture_directory,"/short_ge.hex"},ge);
    lg=$fopen("observed_32_b.hex","w");mg=$fopen("observed_32_mac.hex","w");
    af=0;offset=0;nin=0;beats=0;mac_frame=0;mac_pos=0;
    issue(5,0,0,0,0);
    issue('h405,0,0,0,0);
    issue(1,3,29,35088,0);
    issue('h102,1,0,0,0);
    send_a(0);
    wait(retired==1);
    issue(3,0,0,0,0);
    issue(2,2,0,0,0);
    for(int k=1;k<30;k++) send_a(k);
    wait(retired==30 && mac_frame==30);
    issue(3,0,0,0,0);
    if(first_commit>=30 || af!=30 || starts!=30 || occupancy || faults!==0 || committed!=30 || sent_mac!=89) $fatal(1,"E2E accounting");
    $display("R4_E2E_PASS frames=30 first_data_committed=%d GE1=%d faults=%b",first_commit,mac_frame,faults);
    $fclose(lg);$fclose(mg);
    issue(4,0,0,0,0);
    checking=0;
    repeat(50) @(negedge clk_mac);
    direct;
    wait(sent_mac==90);
    repeat(40) @(negedge clk_mac);
    if(committed || aw_cnt!=89 || accepted_c!=90 || faults!==0) $fatal(1,"SFPC leaked to DDR");
    $display("R3_C_ONLY_PASS ge1_delta=1 ddr_writes_delta=0");
    @(negedge clk_mac);freeze_ge=1;
    for(int k=0;k<129;k++) direct;
    repeat(30) @(negedge clk_c);
    if(!faults[2] || accepted_c!=218 || out_used!=128 || committed!=0) $fatal(1,"overflow admission");
    $display("R3_OVERFLOW_PASS injected=129 accepted=128 overflow=1");
`endif
    $fclose(pl);
    $display("PRJ17_MIG_PASS META=1 DATA=58 DDR_B=59 DDR_AR=59 retired=59 ACK=1");
    $finish;
  end
  initial begin
    #(4ms);
    $fatal(1,"timeout calib=%b commit=%d occ=%d af=%d ack=%d GE1=%d faults=%b ready=%b",calibrated,committed,occupancy,af,ack_frames,sent_mac,faults,host_ready);
  end
