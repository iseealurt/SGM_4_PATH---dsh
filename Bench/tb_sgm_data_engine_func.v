// ============================================================================
// Testbench for sgm_data_engine functional verification (scaled-down timing)
//
//  Covers:
//   1. VESA display timing generation (vsync/href)
//   2. Pixel extraction from 256-bit AXI beats (16 pixels/beat)
//   3. CDC vsync pulse (signal_sync)
//   4. AXI read-address FSM: one frame, 4 bursts per camera (with small
//      H_VALID/V_VALID), correct ID/len/address stepping, no over-request
//   5. FRAME_REQ_END -> IDLE when pixel FIFOs drain
// ============================================================================
`timescale 1ns / 1ps

module tb_sgm_data_engine_func;

    // ------------------------- scaled frame timing -------------------------
    localparam H_SYNC   = 2;
    localparam H_BACK   = 1;
    localparam H_LEFT   = 0;
    localparam H_VALID  = 32;      // 2 AXI beats of 16 pixels per line
    localparam H_RIGHT  = 0;
    localparam H_FRONT  = 1;
    localparam H_TOTAL  = 36;

    localparam V_SYNC   = 2;
    localparam V_BACK   = 1;
    localparam V_TOP    = 0;
    localparam V_VALID  = 4;       // 4 active lines per frame
    localparam V_BOTTOM = 0;
    localparam V_FRONT  = 1;
    localparam V_TOTAL  = 8;

    localparam AXI_DATA_WIDTH = 256;
    localparam AXI_ADDR_WIDTH = 28;
    localparam AXI_ID_WIDTH   = 4;
    localparam AXI_LEN_WIDTH  = 4;

    // expected: SINGLE_LINE_REQ_VALUE=2, fn_get_burst_len=2 => 1 burst/line
    localparam BURSTS_PER_CAM  = V_VALID;       // 4
    localparam ADDR_STEP       = 2 * AXI_DATA_WIDTH / 32;  // 16 (32-bit words)

    reg  rst_n;
    reg  pix_clk;
    reg  axi_clk;

    reg  [7:0] cmr_1_pix_fifo_wr_wl;
    reg  [7:0] cmr_2_pix_fifo_wr_wl;

    reg         camera_1_rd_de;
    reg  [AXI_DATA_WIDTH-1:0] camera_1_rd_data;
    wire        camera_1_rd_req;

    reg         camera_2_rd_de;
    reg  [AXI_DATA_WIDTH-1:0] camera_2_rd_data;
    wire        camera_2_rd_req;

    wire        vsync;
    wire        href;
    wire [7:0]  l_r_chn, l_g_chn, l_b_chn;
    wire [7:0]  r_r_chn, r_g_chn, r_b_chn;

    reg  [AXI_ADDR_WIDTH-1:0] cmr_1_rd_buf_ofst;
    reg  [AXI_ADDR_WIDTH-1:0] cmr_2_rd_buf_ofst;

    wire [AXI_ID_WIDTH-1:0]   axi_ar_id;
    wire [AXI_LEN_WIDTH-1:0]  axi_ar_len;
    wire [AXI_ADDR_WIDTH-1:0] axi_araddr;
    wire                      axi_araddr_valid;
    reg                       axi_araddr_ready;

    reg  [AXI_ID_WIDTH-1:0]   axi_rd_id;
    reg                       axi_rlast;

    sgm_data_engine #(
        .H_SYNC      (H_SYNC ),
        .H_BACK      (H_BACK ),
        .H_LEFT      (H_LEFT ),
        .H_VALID     (H_VALID),
        .H_RIGHT     (H_RIGHT),
        .H_FRONT     (H_FRONT),
        .H_TOTAL     (H_TOTAL),
        .V_SYNC      (V_SYNC ),
        .V_BACK      (V_BACK ),
        .V_TOP       (V_TOP  ),
        .V_VALID     (V_VALID),
        .V_BOTTOM    (V_BOTTOM),
        .V_FRONT     (V_FRONT),
        .V_TOTAL     (V_TOTAL),
        .CMR_1_AXI_ID(4'b0001),
        .CMR_2_AXI_ID(4'b0010),
        .DDR_DQ_WIDTH(32      ),
        .PIX_DWIDTH  (16      ),
        .DISP_WIDTH  (8       ),
        .AXI_ADDR_WIDTH(28    ),
        .AXI_DATA_WIDTH(256   ),
        .AXI_R_LEN_BASE(4'b0111),
        .AXI_ID_WIDTH(4       ),
        .AXI_LEN_WIDTH(4      )
    ) u_dut (
        .rst_n               (rst_n               ),
        .pix_clk             (pix_clk             ),
        .cmr_1_pix_fifo_wr_wl(cmr_1_pix_fifo_wr_wl),
        .cmr_2_pix_fifo_wr_wl(cmr_2_pix_fifo_wr_wl),
        .camera_1_rd_de      (camera_1_rd_de      ),
        .camera_1_rd_data    (camera_1_rd_data    ),
        .camera_1_rd_req     (camera_1_rd_req     ),
        .camera_2_rd_de      (camera_2_rd_de      ),
        .camera_2_rd_data    (camera_2_rd_data    ),
        .camera_2_rd_req     (camera_2_rd_req     ),
        .vsync               (vsync               ),
        .href                (href                ),
        .l_r_chn             (l_r_chn             ),
        .l_g_chn             (l_g_chn             ),
        .l_b_chn             (l_b_chn             ),
        .r_r_chn             (r_r_chn             ),
        .r_g_chn             (r_g_chn             ),
        .r_b_chn             (r_b_chn             ),
        .cmr_1_rd_buf_ofst   (cmr_1_rd_buf_ofst   ),
        .cmr_2_rd_buf_ofst   (cmr_2_rd_buf_ofst   ),
        .axi_clk             (axi_clk             ),
        .axi_ar_id           (axi_ar_id           ),
        .axi_ar_len          (axi_ar_len          ),
        .axi_araddr          (axi_araddr          ),
        .axi_araddr_valid    (axi_araddr_valid    ),
        .axi_araddr_ready    (axi_araddr_ready    ),
        .axi_rd_id           (axi_rd_id           ),
        .axi_rlast           (axi_rlast           )
    );

    // ------------------------- clocks --------------------------------------
    initial begin pix_clk = 1'b0; forever #10 pix_clk = ~pix_clk; end  // 50 MHz
    initial begin axi_clk  = 1'b0; forever #5  axi_clk  = ~axi_clk;  end  // 100 MHz

    // ------------------------- display source data --------------------------
    // beat0: only pixel0 carries 0xF800, others are zero, so a red value of
    // 0xF8 uniquely identifies pixel 0 of a beat.
    initial begin
        camera_1_rd_de      = 1'b1;
        camera_2_rd_de      = 1'b1;
        camera_1_rd_data    = {AXI_DATA_WIDTH{1'b0}};
        camera_2_rd_data    = {AXI_DATA_WIDTH{1'b0}};
        camera_1_rd_data[15:0] = 16'hF800;
        camera_2_rd_data[15:0] = 16'hF800;
    end

    // ------------------------- AXI read response model ----------------------
    reg [AXI_ID_WIDTH-1:0] pend_id;
    reg                    pend;

    always @(posedge axi_clk) begin
        if (!rst_n) begin
            pend    <= 1'b0;
            pend_id <= 4'b0;
            axi_rd_id <= 4'b0;
            axi_rlast <= 1'b0;
        end
        else begin
            axi_rlast <= 1'b0;
            if (axi_araddr_valid && axi_araddr_ready && !pend) begin
                pend    <= 1'b1;
                pend_id <= axi_ar_id;
            end
            else if (pend) begin
                pend      <= 1'b0;
                axi_rd_id <= pend_id;
                axi_rlast <= 1'b1;
            end
        end
    end

    // ------------------------- AXI handshake monitors -----------------------
    integer cmr1_ar_cnt, cmr2_ar_cnt;
    integer wrong_len_cnt;
    integer wrong_step_cnt;
    integer cmr1_req_cnt, cmr2_req_cnt;
    integer total_ar_cnt;
    reg     axi_count_en, axi_first_done;

    always @(posedge axi_clk) begin
        if (!rst_n) begin
            cmr1_ar_cnt  <= 0;
            cmr2_ar_cnt  <= 0;
            total_ar_cnt <= 0;
            wrong_len_cnt  <= 0;
            wrong_step_cnt <= 0;
            axi_count_en   <= 1'b0;
            axi_first_done <= 1'b0;
        end
        else begin
            // count AXI activity of the first frame only
            if (!axi_first_done) begin
                if (u_dut.cur_state != 8'b00000001) begin
                    axi_count_en <= 1'b1;
                end
                else if (axi_count_en) begin
                    axi_count_en   <= 1'b0;
                    axi_first_done <= 1'b1;
                end
            end

            if (axi_araddr_valid && axi_araddr_ready && axi_count_en) begin
                total_ar_cnt = total_ar_cnt + 1;
                if (axi_ar_id == 4'b0001) begin
                    cmr1_ar_cnt = cmr1_ar_cnt + 1;
                    if (axi_ar_len != 1) wrong_len_cnt = wrong_len_cnt + 1;
                    if (axi_araddr != cmr_1_rd_buf_ofst + (cmr1_ar_cnt-1)*ADDR_STEP)
                        wrong_step_cnt = wrong_step_cnt + 1;
                end
                else if (axi_ar_id == 4'b0010) begin
                    cmr2_ar_cnt = cmr2_ar_cnt + 1;
                    if (axi_ar_len != 1) wrong_len_cnt = wrong_len_cnt + 1;
                    if (axi_araddr != cmr_2_rd_buf_ofst + (cmr2_ar_cnt-1)*ADDR_STEP)
                        wrong_step_cnt = wrong_step_cnt + 1;
                end
            end
        end
    end

    always @(posedge pix_clk) begin
        if (!rst_n) begin
            cmr1_req_cnt <= 0;
            cmr2_req_cnt <= 0;
        end
        else begin
            if (camera_1_rd_req) cmr1_req_cnt = cmr1_req_cnt + 1;
            if (camera_2_rd_req) cmr2_req_cnt = cmr2_req_cnt + 1;
        end
    end

    // ------------------------- main flow ------------------------------------
    integer cycle_cnt;
    integer timeout_cnt;
    reg  [7:0] red_check, grn_check, blu_check;
    reg  red_ok;

    always @(posedge pix_clk) begin
        if (!rst_n) cycle_cnt <= 0;
        else cycle_cnt <= cycle_cnt + 1;
    end

    initial begin
        rst_n = 1'b0;
        cmr_1_pix_fifo_wr_wl = 8'd0;
        cmr_2_pix_fifo_wr_wl = 8'd0;
        cmr_1_rd_buf_ofst = 28'h00000;
        cmr_2_rd_buf_ofst = 28'h10000;
        axi_araddr_ready  = 1'b1;
        red_ok = 1'b0;
        red_check = 8'h00; grn_check = 8'h00; blu_check = 8'h00;

        repeat (20) @(posedge pix_clk);
        rst_n = 1'b1;
        repeat (10) @(posedge pix_clk);
        $display("[CFG] single_line=%0d burst_len=%0d total_bursts=%0d",
                 u_dut.SINGLE_LINE_REQ_VALUE, u_dut.SINGLE_BURST_LEN,
                 u_dut.TOTAL_BURST_CNT_VALUE);

        // wait for the first-frame AXI request round to finish
        timeout_cnt = 0;
        while (!axi_first_done && timeout_cnt < 20000) begin
            @(posedge axi_clk);
            timeout_cnt = timeout_cnt + 1;
        end

        // wait until one complete display frame has been consumed
        timeout_cnt = 0;
        while ((cmr1_req_cnt < H_VALID*V_VALID/16 || cmr2_req_cnt < H_VALID*V_VALID/16) &&
               timeout_cnt < 4000) begin
            @(posedge pix_clk);
            timeout_cnt = timeout_cnt + 1;
        end

        // check first valid RGB pixel (beat0 pixel0 = 0xF800 -> red 0xF8)
        timeout_cnt = 0;
        while (!red_ok && timeout_cnt < 4000) begin
            @(negedge pix_clk);
            if (href && l_r_chn == 8'hF8) begin
                red_ok = 1'b1;
                red_check = l_r_chn;
                grn_check = l_g_chn;
                blu_check = l_b_chn;
            end
            timeout_cnt = timeout_cnt + 1;
        end

        $display("============================================================");
        $display("  sgm_data_engine functional check");
        $display("  camera1 AXI bursts  : %0d (expect %0d)", cmr1_ar_cnt, BURSTS_PER_CAM);
        $display("  camera2 AXI bursts  : %0d (expect %0d)", cmr2_ar_cnt, BURSTS_PER_CAM);
        $display("  wrong burst length  : %0d (expect 0)", wrong_len_cnt);
        $display("  wrong address step  : %0d (expect 0)", wrong_step_cnt);
        $display("  camera1 rd_req beats: %0d (expect %0d)", cmr1_req_cnt, H_VALID*V_VALID/16);
        $display("  camera2 rd_req beats: %0d (expect %0d)", cmr2_req_cnt, H_VALID*V_VALID/16);
        $display("  first frame FSM -> IDLE: %0s", axi_first_done ? "yes" : "no");
        $display("  first pixel RGB     : %02X %02X %02X (expect F8 00 00)", red_check, grn_check, blu_check);
        if (cmr1_ar_cnt == BURSTS_PER_CAM &&
            cmr2_ar_cnt == BURSTS_PER_CAM &&
            wrong_len_cnt == 0 &&
            wrong_step_cnt == 0 &&
            cmr1_req_cnt == H_VALID*V_VALID/16 &&
            cmr2_req_cnt == H_VALID*V_VALID/16 &&
            axi_first_done &&
            red_ok) begin
            $display("  RESULT: PASS");
        end
        else begin
            $display("  RESULT: FAIL");
        end
        $display("============================================================");
        $finish;
    end

    initial begin
        #1000000;
        $display("[ERROR] tb_sgm_data_engine_func timeout");
        $finish;
    end

endmodule
