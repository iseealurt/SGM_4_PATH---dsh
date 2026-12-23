// HDMI display output stage (148.5 MHz pixel domain + 742.5 MHz serial clock).
//
// - 1080p60 timing generator (soc_hdmi_timing);
// - reads the double-buffered line RAMs (written by soc_display_fetch in the
//   125 MHz domain) and selects the three SOC_SPEC 11.2 regions:
//     left raw (160,32) 640x480, right raw (1120,32) 640x480,
//     pseudo colour (160,562) 640x480; everything else is black;
// - ready-toggle handshake with the fetch domain (two-flop synchronised):
//   at the start of each display line the bank for that line is consumed if a
//   fresh toggle is present, otherwise the region is black for the whole line;
// - RGB565 -> RGB888 (zero-padded) and DVI/TMDS encode + GTP_OSERDES
//   (rgb2tmds / tmds_encoder / outputserdes from the PG2L200H reference,
//   unchanged logic; reference outputs 74.25/371.25 for 720p -> here
//   148.5/742.5 MHz for 1080p60).
module soc_display_out (
    input  logic        pix_clk,
    input  logic        rst_n,          // pixel-domain reset (async assert/sync release)
    input  logic        tmds_clk,       // 742.5 MHz (5 x pixel clock) from PLL
    input  logic        oclkdiv,        // dedicated 148.5 MHz buffer for OSERDES OCLKDIV
    input  logic [5:0]  ready_tog,      // from fetch, 125 MHz domain
    input  logic [63:0] q_l0, q_l1, q_r0, q_r1, q_p0, q_p1,
    // display-held slot selection from the frame manager (125 MHz domain, async here)
    input  logic [1:0]  hold_slot_l, hold_slot_r, hold_slot_p,
    input  logic        hold_valid_l, hold_valid_r, hold_valid_p,
    output logic        frame_tog,        // toggles every display frame start (acquire request)
    output logic [29:0] disp_raw_l_base, disp_raw_r_base, disp_pseudo_base,
    output logic        disp_en_l, disp_en_r, disp_en_p,
    output logic [7:0]  ra,
    output logic [10:0] disp_line_gray,
    output logic        tmds_clk_p, tmds_clk_n,
    output logic [2:0]  tmds_data_p, tmds_data_n,
    output logic [10:0] dbg_x, dbg_y,
    output logic        dbg_de, dbg_hsync, dbg_vsync
);
    // ---------------------------------------------------------------
    // Timing generator
    // ---------------------------------------------------------------
    logic [11:0] hcnt, vcnt;
    logic [10:0] xpos, ypos;
    logic        hsync, vsync, de, frame_start, line_start;
    soc_hdmi_timing u_timing (
        .pix_clk (pix_clk), .rst_n (rst_n),
        .hsync (hsync), .vsync (vsync), .de (de),
        .hcnt (hcnt), .vcnt (vcnt), .xpos (xpos), .ypos (ypos),
        .frame_start (frame_start), .line_start (line_start)
    );
    assign disp_line_gray = vcnt[10:0] ^ {1'b0, vcnt[10:1]};

    // ---------------------------------------------------------------
    // Display slot acquisition handshake (SOC_SPEC 6.6 / 11.2).
    // At every frame start the pixel domain toggles `frame_tog`; the frame
    // manager (125 MHz) releases the previously held slots and acquires the
    // latest READY raw / pseudo slots, then updates hold_slot_* / hold_valid_*.
    // Those are 2FF-synchronised here and latched at line 68 (well before the
    // first active source line, vcnt 73), so a display frame never switches
    // slots mid-frame.  The latched bases/enables are quasi-static for the
    // rest of the frame and are 2FF-synchronised again in the fetch domain.
    // ---------------------------------------------------------------
    logic [1:0] hsl1, hsl2, hsr1, hsr2, hsp1, hsp2;
    logic       hvl1, hvl2, hvr1, hvr2, hvp1, hvp2;
    always_ff @(posedge pix_clk or negedge rst_n) begin
        if (!rst_n) begin
            hsl1 <= 2'd0; hsl2 <= 2'd0; hsr1 <= 2'd0; hsr2 <= 2'd0; hsp1 <= 2'd0; hsp2 <= 2'd0;
            hvl1 <= 1'b0; hvl2 <= 1'b0; hvr1 <= 1'b0; hvr2 <= 1'b0; hvp1 <= 1'b0; hvp2 <= 1'b0;
        end else begin
            hsl1 <= hold_slot_l; hsl2 <= hsl1;
            hsr1 <= hold_slot_r; hsr2 <= hsr1;
            hsp1 <= hold_slot_p; hsp2 <= hsp1;
            hvl1 <= hold_valid_l; hvl2 <= hvl1;
            hvr1 <= hold_valid_r; hvr2 <= hvr1;
            hvp1 <= hold_valid_p; hvp2 <= hvp1;
        end
    end
    always_ff @(posedge pix_clk or negedge rst_n) begin
        if (!rst_n) begin
            frame_tog <= 1'b0;
            disp_raw_l_base <= 30'd0; disp_raw_r_base <= 30'h0040_0000; disp_pseudo_base <= 30'h00B0_0000;
            disp_en_l <= 1'b0; disp_en_r <= 1'b0; disp_en_p <= 1'b0;
        end else begin
            if (frame_start) frame_tog <= ~frame_tog;
            if ((hcnt == 12'd0) && (vcnt == 12'd68)) begin
                disp_en_l <= hvl2;
                disp_en_r <= hvr2;
                disp_en_p <= hvp2;
                disp_raw_l_base  <= 30'h0000_0000 + {10'd0, hsl2, 20'd0};
                disp_raw_r_base  <= 30'h0040_0000 + {10'd0, hsr2, 20'd0};
                disp_pseudo_base <= 30'h00B0_0000 + {10'd0, hsp2, 20'd0};
            end
        end
    end

    // ---------------------------------------------------------------
    // Ready-toggle synchroniser + line-start evaluation
    // ---------------------------------------------------------------
    logic [5:0] rt1, rt2, used_tog;
    always_ff @(posedge pix_clk or negedge rst_n) begin
        if (!rst_n) begin rt1 <= 6'd0; rt2 <= 6'd0; end
        else begin rt1 <= ready_tog; rt2 <= rt1; end
    end
    wire        line_act = (vcnt >= 12'd41) && (vcnt < 12'd1121);
    wire [10:0] line_y   = line_act ? (vcnt - 12'd41) : 11'h7FF;
    wire        raw_line = line_act && (line_y >= 11'd32) && (line_y < 11'd512);
    wire        ps_line  = line_act && (line_y >= 11'd562) && (line_y < 11'd1042);
    wire        lbank    = ~line_y[0];   // bank written by fetch for target line W is W&1 (line_y = W-41 -> ~line_y[0] == W&1)
    logic       avail_l, avail_r, avail_p;
    always_ff @(posedge pix_clk or negedge rst_n) begin
        if (!rst_n) begin
            used_tog <= 6'd0; avail_l <= 1'b0; avail_r <= 1'b0; avail_p <= 1'b0;
        end else if (line_start) begin
            if (raw_line) begin
                avail_l <= (rt2[lbank]     != used_tog[lbank]);
                avail_r <= (rt2[2 + lbank] != used_tog[2 + lbank]);
                avail_p <= 1'b0;
                if (rt2[lbank]     != used_tog[lbank])     used_tog[lbank]     <= rt2[lbank];
                if (rt2[2 + lbank] != used_tog[2 + lbank]) used_tog[2 + lbank] <= rt2[2 + lbank];
            end else if (ps_line) begin
                avail_p <= (rt2[4 + lbank] != used_tog[4 + lbank]);
                avail_l <= 1'b0; avail_r <= 1'b0;
                if (rt2[4 + lbank] != used_tog[4 + lbank]) used_tog[4 + lbank] <= rt2[4 + lbank];
            end else begin
                avail_l <= 1'b0; avail_r <= 1'b0; avail_p <= 1'b0;
            end
        end
    end

    // ---------------------------------------------------------------
    // Region select (combinational from the timing counters)
    // ---------------------------------------------------------------
    wire in_l = de && (xpos >= 11'd160)  && (xpos < 11'd800)  && (ypos >= 11'd32)  && (ypos < 11'd512);
    wire in_r = de && (xpos >= 11'd1120) && (xpos < 11'd1760) && (ypos >= 11'd32)  && (ypos < 11'd512);
    wire in_p = de && (xpos >= 11'd160)  && (xpos < 11'd800)  && (ypos >= 11'd562) && (ypos < 11'd1042);
    logic [1:0] rsel;
    always_comb begin
        if (in_l)      rsel = 2'd1;
        else if (in_r) rsel = 2'd2;
        else if (in_p) rsel = 2'd3;
        else           rsel = 2'd0;
    end
    wire [10:0] lx = in_l ? (xpos - 11'd160) :
                     in_r ? (xpos - 11'd1120) :
                     in_p ? (xpos - 11'd160) : 11'd0;
    assign ra = {1'b0, lx[9:2]};          // word address 0..159 (all banks share ra)

    // ---------------------------------------------------------------
    // Pixel pipeline: stage 1 registers region info; RAM q arrives next cycle
    // ---------------------------------------------------------------
    logic [1:0]  rsel_q, pixidx_q;
    logic        de_q, hs_q, vs_q, bank_q;
    always_ff @(posedge pix_clk or negedge rst_n) begin
        if (!rst_n) begin
            rsel_q <= 2'd0; pixidx_q <= 2'd0;
            de_q <= 1'b0; hs_q <= 1'b0; vs_q <= 1'b0; bank_q <= 1'b0;
        end else begin
            rsel_q   <= rsel;
            pixidx_q <= lx[1:0];
            de_q     <= de;
            hs_q     <= hsync;
            vs_q     <= vsync;
            bank_q   <= ~ypos[0];       // vcnt&1 (bank written for this line); was ypos[0] = ~(vcnt&1)
        end
    end

    logic [63:0] word_sel;
    always_comb begin
        case (rsel_q)
            2'd1: word_sel = bank_q ? q_l1 : q_l0;
            2'd2: word_sel = bank_q ? q_r1 : q_r0;
            2'd3: word_sel = bank_q ? q_p1 : q_p0;
            default: word_sel = 64'd0;
        endcase
    end
    wire ok_q = ((rsel_q == 2'd1) && avail_l) ||
                ((rsel_q == 2'd2) && avail_r) ||
                ((rsel_q == 2'd3) && avail_p);
    wire [15:0] pix565 = (de_q && ok_q) ? word_sel[pixidx_q*16 +: 16] : 16'h0000;

    // RGB565 -> RGB888 zero-padded expansion (SOC_SPEC 11.2)
    wire [7:0] r8 = {pix565[15:11], 3'b000};
    wire [7:0] g8 = {pix565[10:5],  2'b00};
    wire [7:0] b8 = {pix565[4:0],   3'b000};

    assign dbg_x = xpos; assign dbg_y = ypos;
    assign dbg_de = de; assign dbg_hsync = hsync; assign dbg_vsync = vsync;

    // ---------------------------------------------------------------
    // TMDS encode + serialise (reference modules from the PG2L200H example)
    // ---------------------------------------------------------------
    rgb2tmds u_rgb2tmds (
        .tmds_clk_p (tmds_clk_p), .tmds_clk_n (tmds_clk_n),
        .tmds_data_p (tmds_data_p), .tmds_data_n (tmds_data_n),
        .rstn (rst_n),
        .vid_pdata ({r8, g8, b8}),
        .vid_pvde (de_q), .vid_phsync (hs_q), .vid_pvsync (vs_q),
        .pixelclk (pix_clk), .serialclk (tmds_clk),
        .oclkdiv (oclkdiv), .rstn_ser (1'b1)   // serializer reset tied inactive: GRS_EN handles power-up reset
    );

    /* verilator lint_off UNUSED */
    wire unused_ok = &{1'b0, hcnt[11:0], frame_start, line_act};
    /* verilator lint_on UNUSED */
endmodule
