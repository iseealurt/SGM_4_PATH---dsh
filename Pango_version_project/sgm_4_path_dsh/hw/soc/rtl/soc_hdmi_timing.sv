// 1080p60 HDMI timing generator (SOC_SPEC section 11.1).
//   1920x1080 active, H_TOTAL=2200, V_TOTAL=1125, 148.5 MHz pixel clock.
//   CEA-861 timing: H sync 44 (negative), H back porch 148; V sync 5
//   (positive), V back porch 36.  hsync/vsync polarities follow 1080p60.
module soc_hdmi_timing (
    input  logic        pix_clk,
    input  logic        rst_n,
    output logic        hsync,
    output logic        vsync,
    output logic        de,
    output logic [11:0] hcnt,
    output logic [11:0] vcnt,
    output logic [10:0] xpos,
    output logic [10:0] ypos,
    output logic        frame_start,
    output logic        line_start
);
    localparam logic [11:0] H_TOTAL = 12'd2200;
    localparam logic [11:0] V_TOTAL = 12'd1125;
    localparam logic [11:0] H_SYNC  = 12'd44;
    localparam logic [11:0] H_START = 12'd192;   // 44 + 148
    localparam logic [11:0] H_END   = 12'd2112;  // 192 + 1920
    localparam logic [11:0] V_SYNC  = 12'd5;
    localparam logic [11:0] V_START = 12'd41;    // 5 + 36
    localparam logic [11:0] V_END   = 12'd1121;  // 41 + 1080

    always_ff @(posedge pix_clk or negedge rst_n) begin
        if (!rst_n) begin
            hcnt <= 12'd0;
            vcnt <= 12'd0;
        end else if (hcnt == H_TOTAL - 12'd1) begin
            hcnt <= 12'd0;
            if (vcnt == V_TOTAL - 12'd1) vcnt <= 12'd0;
            else                         vcnt <= vcnt + 12'd1;
        end else begin
            hcnt <= hcnt + 12'd1;
        end
    end

    assign hsync = ~(hcnt < H_SYNC);
    assign vsync =  (vcnt < V_SYNC);
    assign de    = (hcnt >= H_START) && (hcnt < H_END) &&
                   (vcnt >= V_START) && (vcnt < V_END);
    assign xpos  = de ? (hcnt - H_START) : 11'd0;
    assign ypos  = de ? (vcnt - V_START) : 11'd0;
    assign frame_start = (hcnt == 12'd0) && (vcnt == 12'd0);
    assign line_start  = (hcnt == 12'd0);
endmodule
