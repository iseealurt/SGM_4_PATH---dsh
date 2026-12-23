// SoC Link Bench — hwsim: idle SGM stub (v1 basic-link profile).
// Same module name, parameters and port list as hw/sgm_d64/rtl/sgm_axil_top.sv.
// Accepts AXI-Lite CSR accesses with OKAY/0 data and never starts a computation or
// produces output results. v1 only verifies the camera -> RAW -> HDMI path, which is
// independent of SGM (SOC_SPEC 11.2); pseudo region stays black.
`timescale 1ns/1ps

module sgm_axil_top #(
    parameter int IMG_WIDTH             = 640,
    parameter int IMG_HEIGHT            = 480,
    parameter int MAX_MATCH_DEPTH_WIDTH = 6,
    parameter int SGM_P1                = 3,
    parameter int SGM_P2                = 24,
    parameter int SGM_INVALID_COST      = 48,
    parameter int CONF_THRESH_DEFAULT   = 8,
    parameter int USE_FPGA_BACKEND      = 1
)(
    input  logic        aclk,
    input  logic        aresetn,
    input  logic        sgm_clk,
    input  logic [7:0]  s_axil_awaddr,
    input  logic [2:0]  s_axil_awprot,
    input  logic        s_axil_awvalid,
    output logic        s_axil_awready,
    input  logic [31:0] s_axil_wdata,
    input  logic [3:0]  s_axil_wstrb,
    input  logic        s_axil_wvalid,
    output logic        s_axil_wready,
    output logic [1:0]  s_axil_bresp,
    output logic        s_axil_bvalid,
    input  logic        s_axil_bready,
    input  logic [7:0]  s_axil_araddr,
    input  logic [2:0]  s_axil_arprot,
    input  logic        s_axil_arvalid,
    output logic        s_axil_arready,
    output logic [31:0] s_axil_rdata,
    output logic [1:0]  s_axil_rresp,
    output logic        s_axil_rvalid,
    input  logic        s_axil_rready
);
    logic aw_have, w_have, bvalid_r, rvalid_r;

    assign s_axil_awready = ~aw_have & ~bvalid_r;
    assign s_axil_wready  = ~w_have  & ~bvalid_r;
    assign s_axil_bvalid  = bvalid_r;
    assign s_axil_bresp   = 2'b00;
    assign s_axil_arready = ~rvalid_r;
    assign s_axil_rvalid  = rvalid_r;
    assign s_axil_rdata   = 32'd0;
    assign s_axil_rresp   = 2'b00;

    always_ff @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            aw_have  <= 1'b0;
            w_have   <= 1'b0;
            bvalid_r <= 1'b0;
            rvalid_r <= 1'b0;
        end else begin
            // write channel: collect AW and W, then answer one B
            if (!bvalid_r) begin
                if (s_axil_awvalid && s_axil_awready) aw_have <= 1'b1;
                if (s_axil_wvalid  && s_axil_wready)  w_have  <= 1'b1;
                if ((aw_have || (s_axil_awvalid && s_axil_awready)) &&
                    (w_have  || (s_axil_wvalid  && s_axil_wready))) begin
                    bvalid_r <= 1'b1;
                    aw_have  <= 1'b0;
                    w_have   <= 1'b0;
                end
            end else if (s_axil_bready) begin
                bvalid_r <= 1'b0;
            end
            // read channel: zero data, one beat
            if (!rvalid_r) begin
                if (s_axil_arvalid && s_axil_arready) rvalid_r <= 1'b1;
            end else if (s_axil_rready) begin
                rvalid_r <= 1'b0;
            end
        end
    end
endmodule
