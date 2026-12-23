// Display line buffers: 3 regions x 2 banks x 256 words x 64 bits (4 RGB565
// pixels per word; only words 0..159 of each line are used = 640 pixels).
//
// Write side: 125 MHz display_fetch engine.  Read side: 148.5 MHz pixel
// pipeline.  Each bank is a dual-clock synchronous-read RAM; PDS infers one
// GTP_DRM36K per 256x64 array (verified by the dcram_probe test).
// Bank 0/1 hold even/odd target display lines (double buffering).
module soc_display_linebuf (
    input  logic        wclk,
    input  logic        we_l, we_r, we_p,
    input  logic        wbank,
    input  logic [7:0]  wa,
    input  logic [63:0] wd,
    input  logic        rclk,
    input  logic [7:0]  ra,
    output logic [63:0] q_l0, q_l1, q_r0, q_r1, q_p0, q_p1
);
    logic [63:0] ml0 [0:255];
    logic [63:0] ml1 [0:255];
    logic [63:0] mr0 [0:255];
    logic [63:0] mr1 [0:255];
    logic [63:0] mp0 [0:255];
    logic [63:0] mp1 [0:255];

    always_ff @(posedge wclk) begin
        if (we_l && !wbank) ml0[wa] <= wd;
        if (we_l &&  wbank) ml1[wa] <= wd;
        if (we_r && !wbank) mr0[wa] <= wd;
        if (we_r &&  wbank) mr1[wa] <= wd;
        if (we_p && !wbank) mp0[wa] <= wd;
        if (we_p &&  wbank) mp1[wa] <= wd;
    end

    always_ff @(posedge rclk) begin
        q_l0 <= ml0[ra];
        q_l1 <= ml1[ra];
        q_r0 <= mr0[ra];
        q_r1 <= mr1[ra];
        q_p0 <= mp0[ra];
        q_p1 <= mp1[ra];
    end
endmodule
