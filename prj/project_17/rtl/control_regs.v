module control_regs (
    (* X_INTERFACE_INFO="xilinx.com:signal:clock:1.0 aclk CLK" *)
    (* X_INTERFACE_PARAMETER="XIL_INTERFACENAME aclk, ASSOCIATED_BUSIF S_AXI, ASSOCIATED_RESET aresetn" *)
    input wire aclk,
    input wire aresetn,
    input wire [11:0] s_axi_awaddr,
    input wire [2:0] s_axi_awprot,
    input wire s_axi_awvalid,
    output wire s_axi_awready,
    input wire [31:0] s_axi_wdata,
    input wire [3:0] s_axi_wstrb,
    input wire s_axi_wvalid,
    output wire s_axi_wready,
    output reg s_axi_bvalid,
    output reg [1:0] s_axi_bresp,
    input wire s_axi_bready,
    input wire [11:0] s_axi_araddr,
    input wire [2:0] s_axi_arprot,
    input wire s_axi_arvalid,
    output wire s_axi_arready,
    output reg s_axi_rvalid,
    output reg [31:0] s_axi_rdata,
    output wire [1:0] s_axi_rresp,
    input wire s_axi_rready,
    input wire ready, busy, done,
    input wire [511:0] response,
    output reg start,
    output wire [127:0] command
);
    reg [31:0] shadow [0:3];
    reg [511:0] snapshot;
    reg complete;
    reg addr_pending, data_pending;
    reg [11:0] address;
    reg [31:0] data_word;
    reg [3:0] strobes;
    integer lane;

    assign command = {shadow[3],shadow[2],shadow[1],shadow[0]};
    assign s_axi_awready = !addr_pending && !s_axi_bvalid;
    assign s_axi_wready = !data_pending && !s_axi_bvalid;
    assign s_axi_arready = !s_axi_rvalid;
    assign s_axi_rresp = 0;

    always @(posedge aclk) begin
        start <= 0;
        if (!aresetn) begin
            complete <= 0;
            addr_pending <= 0;
            data_pending <= 0;
            s_axi_bvalid <= 0;
            s_axi_rvalid <= 0;
            snapshot <= 0;
        end else begin
            if (done) begin
                snapshot <= response;
                complete <= 1;
            end
            if (s_axi_awvalid && s_axi_awready) begin
                address <= s_axi_awaddr;
                addr_pending <= 1;
            end
            if (s_axi_wvalid && s_axi_wready) begin
                data_word <= s_axi_wdata;
                strobes <= s_axi_wstrb;
                data_pending <= 1;
            end
            if (s_axi_bvalid && s_axi_bready) s_axi_bvalid <= 0;
            if (addr_pending && data_pending) begin
                if (address < 16 && address[1:0] == 0) begin
                    for (lane=0; lane<4; lane=lane+1)
                        if (strobes[lane]) shadow[address[3:2]][lane*8+:8] <= data_word[lane*8+:8];
                    s_axi_bresp <= 0;
                end else if (address == 16 && strobes[0] && data_word[0] && !busy) begin
                    start <= 1;
                    complete <= 0;
                    s_axi_bresp <= 0;
                end else s_axi_bresp <= 2;
                addr_pending <= 0;
                data_pending <= 0;
                s_axi_bvalid <= 1;
            end
            if (s_axi_rvalid && s_axi_rready) s_axi_rvalid <= 0;
            if (s_axi_arvalid && s_axi_arready) begin
                s_axi_rvalid <= 1;
                if (s_axi_araddr == 16) s_axi_rdata <= {29'd0,ready,busy,complete};
                else if (s_axi_araddr >= 64 && s_axi_araddr < 128)
                    s_axi_rdata <= snapshot[s_axi_araddr[5:2]*32+:32];
                else s_axi_rdata <= 0;
            end
        end
    end
endmodule
