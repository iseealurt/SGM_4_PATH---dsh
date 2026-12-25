// SoC Link Bench — testbench top (M0a boot_check + M1 e2e_raw).
// Real soc_top RTL + hwsim replacement modules (same module names as encrypted/IP primitives).
// M0a (default): clocks/reset, UART host, PING / STATUS? checks.
// M1 (+E2E):  dual-camera DVP agent (pclk/vref/href/din, RGB565 hi-byte first),
//             TMDS symbol sink (taps u_disp_out.u_rgb2tmds.pdataoutraw[2:0], after real
//             rgb2tmds/tmds_encoder), frame reconstruction and region CRC32 checks.
// Files used in E2E mode (written by the Python runner into +JOB_DIR, no spaces):
//   frames_left.hex, frames_right.hex : concatenated RGB565 pixels of the image pairs
//   golden_crc.hex                    : left/right region CRC32 (RGB888 bytes), 2 per pair
`timescale 1ns/1ps
module tb_soc_link;

    // ---------------- clocks / reset ----------------
    reg  ref_clk_p = 1'b0;
    wire ref_clk_n = ~ref_clk_p;
    reg  free_clk  = 1'b0;
    reg  rst_board = 1'b1;
    reg  uart_rxd  = 1'b1;
    wire uart_txd;

    always #4.0 ref_clk_p = ~ref_clk_p;          // 125.0 MHz
    always #18.518 free_clk = ~free_clk;         //  27.0 MHz (period 37.037 ns)

    // ---------------- camera pins ----------------
    reg  [7:0] cmr_1_din = 8'd0, cmr_2_din = 8'd0;
    reg        cmr_1_href = 1'b0, cmr_2_href = 1'b0;
    reg        cmr_1_vref = 1'b0, cmr_2_vref = 1'b0;
    reg        cmr_1_pclk = 1'b0, cmr_2_pclk = 1'b0;
    wire       cmr_1_rst, cmr_1_i2c_scl, cmr_2_rst, cmr_2_i2c_scl;
    wire       cmr_1_i2c_sda, cmr_2_i2c_sda;

    // camera pclk: 74.25 MHz, both banks generated from the same source (same phase)
    always #6.734 begin
        cmr_1_pclk = ~cmr_1_pclk;
        cmr_2_pclk = ~cmr_2_pclk;
    end

    // ---------------- TMDS / LED ----------------
    wire [3:0] led;
    wire       tmds_clk_p, tmds_clk_n;
    wire [2:0] tmds_data_p, tmds_data_n;

    // ---------------- DRAM pins ----------------
    wire       mem_cs_n, mem_rst_n, mem_ck, mem_ck_n, mem_cke;
    wire       mem_ras_n, mem_cas_n, mem_we_n, mem_odt;
    wire [14:0] mem_a;
    wire [2:0]  mem_ba;
    wire [3:0]  mem_dqs, mem_dqs_n, mem_dm;
    wire [31:0] mem_dq;

    // ---------------- DUT ----------------
    soc_top dut (
        .ref_clk_p      (ref_clk_p),
        .ref_clk_n      (ref_clk_n),
        .free_clk       (free_clk),
        .rst_board      (rst_board),
        .uart_rxd       (uart_rxd),
        .uart_txd       (uart_txd),
        .led            (led),
        .tmds_clk_p     (tmds_clk_p),
        .tmds_clk_n     (tmds_clk_n),
        .tmds_data_p    (tmds_data_p),
        .tmds_data_n    (tmds_data_n),
        .cmr_1_din      (cmr_1_din),
        .cmr_1_href     (cmr_1_href),
        .cmr_1_vref     (cmr_1_vref),
        .cmr_1_pclk     (cmr_1_pclk),
        .cmr_1_rst      (cmr_1_rst),
        .cmr_1_i2c_scl  (cmr_1_i2c_scl),
        .cmr_1_i2c_sda  (cmr_1_i2c_sda),
        .cmr_2_din      (cmr_2_din),
        .cmr_2_href     (cmr_2_href),
        .cmr_2_vref     (cmr_2_vref),
        .cmr_2_pclk     (cmr_2_pclk),
        .cmr_2_rst      (cmr_2_rst),
        .cmr_2_i2c_scl  (cmr_2_i2c_scl),
        .cmr_2_i2c_sda  (cmr_2_i2c_sda),
        .mem_cs_n       (mem_cs_n),
        .mem_rst_n      (mem_rst_n),
        .mem_ck         (mem_ck),
        .mem_ck_n       (mem_ck_n),
        .mem_cke        (mem_cke),
        .mem_ras_n      (mem_ras_n),
        .mem_cas_n      (mem_cas_n),
        .mem_we_n       (mem_we_n),
        .mem_odt        (mem_odt),
        .mem_a          (mem_a),
        .mem_ba         (mem_ba),
        .mem_dqs        (mem_dqs),
        .mem_dqs_n      (mem_dqs_n),
        .mem_dq         (mem_dq),
        .mem_dm         (mem_dm)
    );

    // ---------------- UART host (M0a, 115200 8N1) ----------------
    localparam real UART_BIT_NS = 1.0e9/115200.0;   // 8680.555 ns
    reg  [7:0] rx_bytes [0:63];
    integer    rx_count;
    initial rx_count = 0;

    initial begin : uart_mon
        reg [7:0] b;
        integer k;
        forever begin
            @(negedge uart_txd);
            #(UART_BIT_NS * 1.5);
            for (k = 0; k < 8; k = k + 1) begin
                b[k] = uart_txd;
                #(UART_BIT_NS);
            end
            rx_bytes[rx_count] = b;
            rx_count = rx_count + 1;
        end
    end

    task automatic uart_send_byte(input [7:0] b);
        integer k;
        begin
            uart_rxd = 1'b0;
            #(UART_BIT_NS);
            for (k = 0; k < 8; k = k + 1) begin
                uart_rxd = b[k];
                #(UART_BIT_NS);
            end
            uart_rxd = 1'b1;
            #(UART_BIT_NS);
        end
    endtask

    integer errors;
    initial errors = 0;

    // ---------------- M0a boot check (default, no +E2E) ----------------
    initial begin : m0a_main
        if (!$test$plusargs("E2E")) begin
            rst_board = 1'b0;
            #1000;
            rst_board = 1'b1;
            #20000; // 20 us after reset release
            $display("SOCLINK_BOOT t=%0t ps", $time);
            $display("SOCLINK_BOOT pll_sys_lock=%b pll_disp_lock=%b ddr_init_done=%b",
                     dut.pll_sys_lock, dut.pll_disp_lock, dut.ddr_init_done);
            $display("SOCLINK_BOOT led=%b", led);
            $display("SOCLINK_BOOT ddrphy_cpd_lock=%b ddr_pll_lock=%b",
                     dut.ddrphy_cpd_lock, dut.ddr_pll_lock);
            if (dut.pll_sys_lock !== 1'b1 || dut.pll_disp_lock !== 1'b1 || dut.ddr_init_done !== 1'b1) begin
                errors = errors + 1;
                $display("CHECK boot_locks FAIL");
            end else begin
                $display("CHECK boot_locks PASS");
            end
            // ---- UART PING / expect "OK PONG" ----
            uart_send_byte("P"); uart_send_byte("I"); uart_send_byte("N"); uart_send_byte("G");
            uart_send_byte(8'h0d); uart_send_byte(8'h0a);
            #1500000;
            begin : uart_chk
                integer i, found;
                found = 0;
                $write("SOCLINK_UART_RX \"");
                for (i = 0; i < rx_count; i = i + 1) $write("%c", rx_bytes[i]);
                $write("\"\n");
                for (i = 0; i + 7 <= rx_count; i = i + 1) begin
                    if (rx_bytes[i] == "O" && rx_bytes[i+1] == "K" && rx_bytes[i+2] == " " &&
                        rx_bytes[i+3] == "P" && rx_bytes[i+4] == "O" && rx_bytes[i+5] == "N" &&
                        rx_bytes[i+6] == "G") found = 1;
                end
                if (found) $display("CHECK boot_uart_ping PASS");
                else begin errors = errors + 1; $display("CHECK boot_uart_ping FAIL rx_count=%0d", rx_count); end
            end
            // ---- UART STATUS? / expect "OK STATUS ..." ----
            begin : status_cmd
                integer i, found;
                rx_count = 0;
                uart_send_byte("S"); uart_send_byte("T"); uart_send_byte("A"); uart_send_byte("T");
                uart_send_byte("U"); uart_send_byte("S"); uart_send_byte("?"); uart_send_byte(8'h0d); uart_send_byte(8'h0a);
                #1400000;
                $write("SOCLINK_UART_STATUS_RX \"");
                for (i = 0; i < rx_count; i = i + 1) $write("%c", rx_bytes[i]);
                $write("\"\n");
                found = 0;
                for (i = 0; i + 9 <= rx_count; i = i + 1) begin
                    if (rx_bytes[i] == "O" && rx_bytes[i+1] == "K" && rx_bytes[i+2] == " " &&
                        rx_bytes[i+3] == "S" && rx_bytes[i+4] == "T" && rx_bytes[i+5] == "A" &&
                        rx_bytes[i+6] == "T" && rx_bytes[i+7] == "U" && rx_bytes[i+8] == "S") found = 1;
                end
                if (found) $display("CHECK boot_status_reply PASS");
                else begin errors = errors + 1; $display("CHECK boot_status_reply FAIL rx_count=%0d", rx_count); end
            end
            $display("SOCLINK_M0A_DONE errors=%0d at %0t", errors, $time);
            $finish;
        end
    end

    // ==================================================================
    // M1: E2E raw data-link capture (enabled by +E2E)
    // ==================================================================
    localparam integer MAX_PAIRS = 4;
    localparam integer IMG_PIX   = 307200;     // 640*480
    localparam integer DISP_PIX  = 2073600;    // 1920*1080

    reg        e2e_en;
    initial    e2e_en = $test$plusargs("E2E");
    integer    npairs;
    string     job_dir;
    reg        dump_caps;

    // input frames (RGB565, row-major) and golden region CRC32s
    reg [15:0] limg [0:MAX_PAIRS*IMG_PIX-1];
    reg [15:0] rimg [0:MAX_PAIRS*IMG_PIX-1];
    reg [31:0] golden_crc [0:8];

    // M2 full_stub (+FULL): pseudo-colour golden CRCs per pair (Python-computed from the
    // stub formula + identity-LUT rect masks), pseudo region capture and CORR checks.
    reg        full_en;
    reg        auto_pseudo_crc;   // +PSEUDO_AUTOCRC: take the expected pseudo CRC from the committed PSEUDO slot instead of golden_pseudo.hex (real SGM RTL profile: no formula golden)
    reg        last_full_ok;      // last completed display frame showed raw=last pair, pseudo=last pair, all regions complete
    reg [31:0] golden_pseudo_crc [0:MAX_PAIRS-1];
    integer    rect_evt, pc_evt;
    initial begin
        full_en = $test$plusargs("FULL");
        auto_pseudo_crc = $test$plusargs("PSEUDO_AUTOCRC");
        last_full_ok = 1'b0;
        rect_evt = 0;
        pc_evt = 0;
    end

    // capture buffers for the current display frame (RGB565 reconstructed from decoded RGB888)
    reg [15:0] cap_l [0:IMG_PIX-1];
    reg [15:0] cap_r [0:IMG_PIX-1];
    reg [15:0] cap_p [0:IMG_PIX-1];

    // ------------------------------------------------------------------
    // functions: TMDS decode (DVI 1.0) and CRC32 (zlib-compatible)
    // ------------------------------------------------------------------
    function automatic [7:0] tmds_dec8(input [9:0] s);
        reg [8:0] q;
        reg [7:0] d;
        integer i;
        begin
            q[8] = s[8];
            q[7:0] = s[9] ? ~s[7:0] : s[7:0];
            d[0] = q[0];
            for (i = 1; i < 8; i = i + 1)
                d[i] = q[8] ? (q[i] ^ q[i-1]) : ~(q[i] ^ q[i-1]);
            tmds_dec8 = d;
        end
    endfunction

    function automatic [31:0] crc32_byte(input [31:0] c, input [7:0] d);
        reg [31:0] x;
        integer i;
        begin
            x = c;
            for (i = 0; i < 8; i = i + 1)
                x = (x[0] ^ d[i]) ? ((x >> 1) ^ 32'hEDB88320) : (x >> 1);
            crc32_byte = x;
        end
    endfunction

    // ------------------------------------------------------------------
    // TMDS symbol sink + frame reconstruction
    // ------------------------------------------------------------------
    wire pix_clk = dut.pix_clk148m5;
    reg [3:0]  de_sr, hs_sr, vs_sr;
    reg [10:0] x_sr0, x_sr1, x_sr2, x_sr3;
    reg [10:0] y_sr0, y_sr1, y_sr2, y_sr3;

    reg [31:0] crc_l, crc_r, crc_p;
    integer    pix_l, pix_r, pix_p;
    integer    nonblack_pseudo, nonblack_other, lowbit_err, active_pixels, nb_l, nb_r;
    integer    disp_frame;
    reg        frame_open;
    reg        pair_seen [0:MAX_PAIRS-1];
    reg        pair_dumped [0:MAX_PAIRS-1];
    reg        pseudo_seen [0:MAX_PAIRS-1];
    reg        pseudo_dumped [0:MAX_PAIRS-1];
    integer    qi;
    reg        dbg_dumped;
    initial begin
        for (qi = 0; qi < MAX_PAIRS; qi = qi + 1) begin
            pair_seen[qi] = 1'b0;
            pair_dumped[qi] = 1'b0;
            pseudo_seen[qi] = 1'b0;
            pseudo_dumped[qi] = 1'b0;
        end
        disp_frame = 0;
        dbg_dumped = 1'b0;
        frame_open = 1'b0;
        de_sr = 4'd0; hs_sr = 4'd0; vs_sr = 4'd0;
        x_sr0 = 0; x_sr1 = 0; x_sr2 = 0; x_sr3 = 0;
        y_sr0 = 0; y_sr1 = 0; y_sr2 = 0; y_sr3 = 0;
    end

    // decode results for current sampled cycle
    reg [9:0] sym0, sym1, sym2;
    reg [7:0] b8, g8, r8;
    reg [15:0] pix565;
    reg [31:0] crc_l_fin, crc_r_fin, crc_p_fin;
    integer    ml, mr, mp, kk, ii, fd;
    string     fpath;

    // ---- debug probes (M1 bring-up; harmless for acceptance) ----
    wire dbg_aclk = dut.aclk125;
    integer cg1, cb1, ce1, cs1, cg2, cb2, ce2, cs2;
    initial begin cg1=0; cb1=0; ce1=0; cs1=0; cg2=0; cb2=0; ce2=0; cs2=0; end
    integer cnt_arhs, cnt_rhs, cnt_busy, cnt_ready_to, cnt_m5aw, cnt_icbusy;
    integer h0,h1,h2,h3,h4,h5,h6,h7;
    reg [5:0] ready_prev;
    initial begin cnt_arhs=0; cnt_rhs=0; cnt_busy=0; cnt_ready_to=0; cnt_m5aw=0; cnt_icbusy=0; ready_prev=0; h0=0;h1=0;h2=0;h3=0;h4=0;h5=0;h6=0;h7=0; end
    always @(posedge dbg_aclk) begin
        if (dut.m4_arvalid && dut.m4_arready) cnt_arhs = cnt_arhs + 1;
        if (dut.m4_rvalid && dut.m4_rready) cnt_rhs = cnt_rhs + 1;
        if (dut.u_disp_fetch.fst != 0) cnt_busy = cnt_busy + 1;
        if (dut.u_disp_fetch.ready_tog != ready_prev) cnt_ready_to = cnt_ready_to + 1;
        ready_prev <= dut.u_disp_fetch.ready_tog;
        if (dut.m5_awvalid && dut.m5_awready) cnt_m5aw = cnt_m5aw + 1;
        if (dut.u_axi_ic.state_reg != 0) cnt_icbusy = cnt_icbusy + 1;
        case (dut.u_axi_ic.state_reg)
            3'd0: h0 = h0 + 1; 3'd1: h1 = h1 + 1; 3'd2: h2 = h2 + 1; 3'd3: h3 = h3 + 1;
            3'd4: h4 = h4 + 1; 3'd5: h5 = h5 + 1; 3'd6: h6 = h6 + 1; 3'd7: h7 = h7 + 1;
        endcase
        if (dut.cam1_ev_good) cg1 = cg1 + 1;
        if (dut.cam1_ev_bad)  cb1 = cb1 + 1;
        if (dut.cam1_dma_err) ce1 = ce1 + 1;
        if (dut.cam1_ev_starve) cs1 = cs1 + 1;
        if (dut.cam2_ev_good) cg2 = cg2 + 1;
        if (dut.cam2_ev_bad)  cb2 = cb2 + 1;
        if (dut.cam2_dma_err) ce2 = ce2 + 1;
        if (dut.cam2_ev_starve) cs2 = cs2 + 1;
    end

    // ==================================================================
    // DDR / AXI traffic statistics (performance diagnostics, +E2E runs)
    // Measured at the DDR slave port (dut.ddr_* = hwsim/axi_ram in sim)
    // and at each of the 8 AXI master ports of u_axi_ic (125 MHz domain).
    // DDR beats are 256-bit (32 B); wr_bytes uses WSTRB popcount.
    // ==================================================================
    function automatic integer popcount32(input [31:0] v);
        integer i;
        begin
            popcount32 = 0;
            for (i = 0; i < 32; i = i + 1) popcount32 = popcount32 + v[i];
        end
    endfunction

    longint ddr_rd_beats, ddr_wr_beats, ddr_wr_bytes;
    longint ddr_ar_cnt, ddr_aw_cnt, ddr_ar_len_sum, ddr_aw_len_sum;
    longint ddr_ar_len0, ddr_ar_len7, ddr_ar_len15, ddr_ar_len255, ddr_ar_len_other;
    longint ddr_aw_len0, ddr_aw_len7, ddr_aw_len15, ddr_aw_len255, ddr_aw_len_other;
    longint ddr_ar_stall, ddr_aw_stall, ddr_w_stall, ddr_r_stall;
    longint m_rd_beats [0:7], m_wr_beats [0:7], m_ar_cnt [0:7], m_aw_cnt [0:7];
    longint m_ar_stall [0:7], m_aw_stall [0:7];
    longint mon_cycles;
    longint prev_rd_beats, prev_wr_beats, prev_wr_bytes, prev_ar_cnt, prev_aw_cnt;
    longint prev_ar_stall, prev_aw_stall, prev_w_stall, prev_r_stall, prev_cycles;
    longint prev_m_rd [0:7], prev_m_wr [0:7], prev_m_ar [0:7], prev_m_aw [0:7];
    integer mon_i;
    initial begin
        ddr_rd_beats=0; ddr_wr_beats=0; ddr_wr_bytes=0; ddr_ar_cnt=0; ddr_aw_cnt=0;
        ddr_ar_len_sum=0; ddr_aw_len_sum=0; ddr_ar_stall=0; ddr_aw_stall=0; ddr_w_stall=0; ddr_r_stall=0;
        ddr_ar_len0=0; ddr_ar_len7=0; ddr_ar_len15=0; ddr_ar_len255=0; ddr_ar_len_other=0;
        ddr_aw_len0=0; ddr_aw_len7=0; ddr_aw_len15=0; ddr_aw_len255=0; ddr_aw_len_other=0;
        mon_cycles=0; prev_rd_beats=0; prev_wr_beats=0; prev_wr_bytes=0; prev_ar_cnt=0; prev_aw_cnt=0;
        prev_ar_stall=0; prev_aw_stall=0; prev_w_stall=0; prev_r_stall=0; prev_cycles=0;
        for (mon_i = 0; mon_i < 8; mon_i = mon_i + 1) begin
            m_rd_beats[mon_i]=0; m_wr_beats[mon_i]=0; m_ar_cnt[mon_i]=0; m_aw_cnt[mon_i]=0;
            m_ar_stall[mon_i]=0; m_aw_stall[mon_i]=0;
            prev_m_rd[mon_i]=0; prev_m_wr[mon_i]=0; prev_m_ar[mon_i]=0; prev_m_aw[mon_i]=0;
        end
    end

    always @(posedge dbg_aclk) begin : ddr_axi_stats
        mon_cycles = mon_cycles + 1;
        // DDR slave (axi_ram) side
        if (dut.ddr_rvalid && dut.ddr_rready) ddr_rd_beats = ddr_rd_beats + 1;
        if (dut.ddr_wvalid && dut.ddr_wready) begin
            ddr_wr_beats = ddr_wr_beats + 1;
            ddr_wr_bytes = ddr_wr_bytes + popcount32(dut.ddr_wstrb);
        end
        if (dut.ddr_arvalid && dut.ddr_arready) begin
            ddr_ar_cnt = ddr_ar_cnt + 1;
            ddr_ar_len_sum = ddr_ar_len_sum + dut.ddr_arlen + 1;
            case (dut.ddr_arlen)
                8'd0:   ddr_ar_len0 = ddr_ar_len0 + 1;
                8'd7:   ddr_ar_len7 = ddr_ar_len7 + 1;
                8'd15:  ddr_ar_len15 = ddr_ar_len15 + 1;
                8'd255: ddr_ar_len255 = ddr_ar_len255 + 1;
                default: ddr_ar_len_other = ddr_ar_len_other + 1;
            endcase
        end
        if (dut.ddr_awvalid && dut.ddr_awready) begin
            ddr_aw_cnt = ddr_aw_cnt + 1;
            ddr_aw_len_sum = ddr_aw_len_sum + dut.ddr_awlen + 1;
            case (dut.ddr_awlen)
                8'd0:   ddr_aw_len0 = ddr_aw_len0 + 1;
                8'd7:   ddr_aw_len7 = ddr_aw_len7 + 1;
                8'd15:  ddr_aw_len15 = ddr_aw_len15 + 1;
                8'd255: ddr_aw_len255 = ddr_aw_len255 + 1;
                default: ddr_aw_len_other = ddr_aw_len_other + 1;
            endcase
        end
        if (dut.ddr_arvalid && !dut.ddr_arready) ddr_ar_stall = ddr_ar_stall + 1;
        if (dut.ddr_awvalid && !dut.ddr_awready) ddr_aw_stall = ddr_aw_stall + 1;
        if (dut.ddr_wvalid  && !dut.ddr_wready)  ddr_w_stall  = ddr_w_stall + 1;
        if (dut.ddr_rvalid  && !dut.ddr_rready)  ddr_r_stall  = ddr_r_stall + 1;

        // per-master (u_axi_ic master ports): accepted requests & data beats
        if (dut.m0_awvalid && dut.m0_awready) m_aw_cnt[0] = m_aw_cnt[0] + 1;
        if (dut.m0_wvalid  && dut.m0_wready ) m_wr_beats[0] = m_wr_beats[0] + 1;
        if (dut.m1_arvalid && dut.m1_arready) m_ar_cnt[1] = m_ar_cnt[1] + 1;
        if (dut.m1_rvalid  && dut.m1_rready ) m_rd_beats[1] = m_rd_beats[1] + 1;
        if (dut.m2_arvalid && dut.m2_arready) m_ar_cnt[2] = m_ar_cnt[2] + 1;
        if (dut.m2_rvalid  && dut.m2_rready ) m_rd_beats[2] = m_rd_beats[2] + 1;
        if (dut.m2_awvalid && dut.m2_awready) m_aw_cnt[2] = m_aw_cnt[2] + 1;
        if (dut.m2_wvalid  && dut.m2_wready ) m_wr_beats[2] = m_wr_beats[2] + 1;
        if (dut.m3_arvalid && dut.m3_arready) m_ar_cnt[3] = m_ar_cnt[3] + 1;
        if (dut.m3_rvalid  && dut.m3_rready ) m_rd_beats[3] = m_rd_beats[3] + 1;
        if (dut.m3_awvalid && dut.m3_awready) m_aw_cnt[3] = m_aw_cnt[3] + 1;
        if (dut.m3_wvalid  && dut.m3_wready ) m_wr_beats[3] = m_wr_beats[3] + 1;
        if (dut.m4_arvalid && dut.m4_arready) m_ar_cnt[4] = m_ar_cnt[4] + 1;
        if (dut.m4_rvalid  && dut.m4_rready ) m_rd_beats[4] = m_rd_beats[4] + 1;
        if (dut.m5_awvalid && dut.m5_awready) m_aw_cnt[5] = m_aw_cnt[5] + 1;
        if (dut.m5_wvalid  && dut.m5_wready ) m_wr_beats[5] = m_wr_beats[5] + 1;
        if (dut.m6_awvalid && dut.m6_awready) m_aw_cnt[6] = m_aw_cnt[6] + 1;
        if (dut.m6_wvalid  && dut.m6_wready ) m_wr_beats[6] = m_wr_beats[6] + 1;
        if (dut.m7_awvalid && dut.m7_awready) m_aw_cnt[7] = m_aw_cnt[7] + 1;
        if (dut.m7_wvalid  && dut.m7_wready ) m_wr_beats[7] = m_wr_beats[7] + 1;
        // request stalls seen by masters (arbitration/latency backpressure)
        if (dut.m1_arvalid && !dut.m1_arready) m_ar_stall[1] = m_ar_stall[1] + 1;
        if (dut.m2_arvalid && !dut.m2_arready) m_ar_stall[2] = m_ar_stall[2] + 1;
        if (dut.m2_awvalid && !dut.m2_awready) m_aw_stall[2] = m_aw_stall[2] + 1;
        if (dut.m3_arvalid && !dut.m3_arready) m_ar_stall[3] = m_ar_stall[3] + 1;
        if (dut.m3_awvalid && !dut.m3_awready) m_aw_stall[3] = m_aw_stall[3] + 1;
        if (dut.m4_arvalid && !dut.m4_arready) m_ar_stall[4] = m_ar_stall[4] + 1;
    end

    task automatic report_ddr_frame(input integer fdisp);
        longint drd, dwr, dwrb, dcyc, dtime_us, rd_mbps_x100, wr_mbps_x100;
        longint dar, daw, dar_st, daw_st, dw_st, dr_st;
        begin
            drd  = ddr_rd_beats - prev_rd_beats;
            dwr  = ddr_wr_beats - prev_wr_beats;
            dwrb = ddr_wr_bytes - prev_wr_bytes;
            dcyc = mon_cycles - prev_cycles;
            if (dcyc < 1) dcyc = 1;
            dtime_us = dcyc / 125;  // 125 cycles per us @125MHz
            rd_mbps_x100 = (drd * 32 * 12500) / dcyc;
            wr_mbps_x100 = (dwr * 32 * 12500) / dcyc;
            dar = ddr_ar_cnt - prev_ar_cnt; daw = ddr_aw_cnt - prev_aw_cnt;
            dar_st = ddr_ar_stall - prev_ar_stall; daw_st = ddr_aw_stall - prev_aw_stall;
            dw_st = ddr_w_stall - prev_w_stall; dr_st = ddr_r_stall - prev_r_stall;
            $display("DDRSTAT frame=%0d cyc=%0d dt_us=%0d rd_beats=%0d wr_beats=%0d wr_bytes=%0d rd_mbps_x100=%0d wr_mbps_x100=%0d ar=%0d aw=%0d ar_stall=%0d aw_stall=%0d w_stall=%0d r_stall=%0d m_rd=%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d m_wr=%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d m_ar=%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d m_aw=%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
                     fdisp, mon_cycles, dtime_us, drd, dwr, dwrb, rd_mbps_x100, wr_mbps_x100,
                     dar, daw, dar_st, daw_st, dw_st, dr_st,
                     m_rd_beats[0]-prev_m_rd[0], m_rd_beats[1]-prev_m_rd[1], m_rd_beats[2]-prev_m_rd[2], m_rd_beats[3]-prev_m_rd[3],
                     m_rd_beats[4]-prev_m_rd[4], m_rd_beats[5]-prev_m_rd[5], m_rd_beats[6]-prev_m_rd[6], m_rd_beats[7]-prev_m_rd[7],
                     m_wr_beats[0]-prev_m_wr[0], m_wr_beats[1]-prev_m_wr[1], m_wr_beats[2]-prev_m_wr[2], m_wr_beats[3]-prev_m_wr[3],
                     m_wr_beats[4]-prev_m_wr[4], m_wr_beats[5]-prev_m_wr[5], m_wr_beats[6]-prev_m_wr[6], m_wr_beats[7]-prev_m_wr[7],
                     m_ar_cnt[0]-prev_m_ar[0], m_ar_cnt[1]-prev_m_ar[1], m_ar_cnt[2]-prev_m_ar[2], m_ar_cnt[3]-prev_m_ar[3],
                     m_ar_cnt[4]-prev_m_ar[4], m_ar_cnt[5]-prev_m_ar[5], m_ar_cnt[6]-prev_m_ar[6], m_ar_cnt[7]-prev_m_ar[7],
                     m_aw_cnt[0]-prev_m_aw[0], m_aw_cnt[1]-prev_m_aw[1], m_aw_cnt[2]-prev_m_aw[2], m_aw_cnt[3]-prev_m_aw[3],
                     m_aw_cnt[4]-prev_m_aw[4], m_aw_cnt[5]-prev_m_aw[5], m_aw_cnt[6]-prev_m_aw[6], m_aw_cnt[7]-prev_m_aw[7]);
            prev_rd_beats=ddr_rd_beats; prev_wr_beats=ddr_wr_beats; prev_wr_bytes=ddr_wr_bytes;
            prev_ar_cnt=ddr_ar_cnt; prev_aw_cnt=ddr_aw_cnt;
            prev_ar_stall=ddr_ar_stall; prev_aw_stall=ddr_aw_stall; prev_w_stall=ddr_w_stall; prev_r_stall=ddr_r_stall;
            prev_cycles=mon_cycles;
            for (mon_i = 0; mon_i < 8; mon_i = mon_i + 1) begin
                prev_m_rd[mon_i]=m_rd_beats[mon_i]; prev_m_wr[mon_i]=m_wr_beats[mon_i];
                prev_m_ar[mon_i]=m_ar_cnt[mon_i]; prev_m_aw[mon_i]=m_aw_cnt[mon_i];
            end
        end
    endtask

    task automatic report_ddr_totals();
        begin
            $display("DDR_STATS cycles=%0d rd_beats=%0d rd_bytes=%0d wr_beats=%0d wr_bytes=%0d ar=%0d aw=%0d ar_len_sum=%0d aw_len_sum=%0d ar_len0=%0d ar_len7=%0d ar_len15=%0d ar_len255=%0d ar_len_other=%0d aw_len0=%0d aw_len7=%0d aw_len15=%0d aw_len255=%0d aw_len_other=%0d ar_stall=%0d aw_stall=%0d w_stall=%0d r_stall=%0d m_ar=%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d m_aw=%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d m_rd=%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d m_wr=%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d m_ar_stall=%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d m_aw_stall=%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
                     mon_cycles, ddr_rd_beats, ddr_rd_beats*32, ddr_wr_beats, ddr_wr_bytes,
                     ddr_ar_cnt, ddr_aw_cnt, ddr_ar_len_sum, ddr_aw_len_sum,
                     ddr_ar_len0, ddr_ar_len7, ddr_ar_len15, ddr_ar_len255, ddr_ar_len_other,
                     ddr_aw_len0, ddr_aw_len7, ddr_aw_len15, ddr_aw_len255, ddr_aw_len_other,
                     ddr_ar_stall, ddr_aw_stall, ddr_w_stall, ddr_r_stall,
                     m_ar_cnt[0],m_ar_cnt[1],m_ar_cnt[2],m_ar_cnt[3],m_ar_cnt[4],m_ar_cnt[5],m_ar_cnt[6],m_ar_cnt[7],
                     m_aw_cnt[0],m_aw_cnt[1],m_aw_cnt[2],m_aw_cnt[3],m_aw_cnt[4],m_aw_cnt[5],m_aw_cnt[6],m_aw_cnt[7],
                     m_rd_beats[0],m_rd_beats[1],m_rd_beats[2],m_rd_beats[3],m_rd_beats[4],m_rd_beats[5],m_rd_beats[6],m_rd_beats[7],
                     m_wr_beats[0],m_wr_beats[1],m_wr_beats[2],m_wr_beats[3],m_wr_beats[4],m_wr_beats[5],m_wr_beats[6],m_wr_beats[7],
                     m_ar_stall[0],m_ar_stall[1],m_ar_stall[2],m_ar_stall[3],m_ar_stall[4],m_ar_stall[5],m_ar_stall[6],m_ar_stall[7],
                     m_aw_stall[0],m_aw_stall[1],m_aw_stall[2],m_aw_stall[3],m_aw_stall[4],m_aw_stall[5],m_aw_stall[6],m_aw_stall[7]);
        end
    endtask

    always @(posedge pix_clk) begin : tmds_sink
        // 4-cycle delay line: symbol at cycle s belongs to display coords of s-4
        de_sr <= {de_sr[2:0], dut.disp_dbg_de};
        hs_sr <= {hs_sr[2:0], dut.disp_dbg_hsync};
        vs_sr <= {vs_sr[2:0], dut.disp_dbg_vsync};
        x_sr0 <= dut.disp_dbg_x; x_sr1 <= x_sr0; x_sr2 <= x_sr1; x_sr3 <= x_sr2;
        y_sr0 <= dut.disp_dbg_y; y_sr1 <= y_sr0; y_sr2 <= y_sr1; y_sr3 <= y_sr2;

        if (e2e_en && de_sr[3]) begin
            sym0 = dut.u_disp_out.u_rgb2tmds.pdataoutraw[0]; // blue
            sym1 = dut.u_disp_out.u_rgb2tmds.pdataoutraw[1]; // green
            sym2 = dut.u_disp_out.u_rgb2tmds.pdataoutraw[2]; // red
            b8 = tmds_dec8(sym0);
            g8 = tmds_dec8(sym1);
            r8 = tmds_dec8(sym2);
            pix565 = {r8[7:3], g8[7:2], b8[7:3]};

            if (x_sr3 == 11'd0 && y_sr3 == 11'd0) begin
                crc_l = 32'hFFFF_FFFF; crc_r = 32'hFFFF_FFFF; crc_p = 32'hFFFF_FFFF;
                pix_l = 0; pix_r = 0; pix_p = 0;
                nonblack_pseudo = 0; nonblack_other = 0; lowbit_err = 0; active_pixels = 0;
                nb_l = 0; nb_r = 0;
                frame_open = 1'b1;
            end
            if (frame_open) begin
                if (x_sr3 >= 11'd160 && x_sr3 < 11'd800 && y_sr3 >= 11'd32 && y_sr3 < 11'd512) begin
                    crc_l = crc32_byte(crc32_byte(crc32_byte(crc_l, r8), g8), b8);
                    if (pix_l < IMG_PIX) cap_l[pix_l] = pix565;
                    if (r8 != 8'd0 || g8 != 8'd0 || b8 != 8'd0) nb_l = nb_l + 1;
                    pix_l = pix_l + 1;
                end else if (x_sr3 >= 11'd1120 && x_sr3 < 11'd1760 && y_sr3 >= 11'd32 && y_sr3 < 11'd512) begin
                    crc_r = crc32_byte(crc32_byte(crc32_byte(crc_r, r8), g8), b8);
                    if (pix_r < IMG_PIX) cap_r[pix_r] = pix565;
                    if (r8 != 8'd0 || g8 != 8'd0 || b8 != 8'd0) nb_r = nb_r + 1;
                    pix_r = pix_r + 1;
                end else if (x_sr3 >= 11'd160 && x_sr3 < 11'd800 && y_sr3 >= 11'd562 && y_sr3 < 11'd1042) begin
                    // pseudo-colour region: CRC32 over the captured RGB565 pixels (little-endian
                    // byte order low then high, same as imageproc.pseudo_crc) + pixel dump.
                    crc_p = crc32_byte(crc32_byte(crc_p, pix565[7:0]), pix565[15:8]);
                    if (pix_p < IMG_PIX) cap_p[pix_p] = pix565;
                    pix_p = pix_p + 1;
                    if (r8 != 8'd0 || g8 != 8'd0 || b8 != 8'd0) nonblack_pseudo = nonblack_pseudo + 1;
                end else begin
                    if (r8 != 8'd0 || g8 != 8'd0 || b8 != 8'd0) nonblack_other = nonblack_other + 1;
                end
                if (r8[2:0] != 3'd0 || g8[1:0] != 2'd0 || b8[2:0] != 3'd0) lowbit_err = lowbit_err + 1;
                active_pixels = active_pixels + 1;

                if (x_sr3 == 11'd1919 && y_sr3 == 11'd1079) begin
                    crc_l_fin = crc_l ^ 32'hFFFF_FFFF;
                    crc_r_fin = crc_r ^ 32'hFFFF_FFFF;
                    crc_p_fin = crc_p ^ 32'hFFFF_FFFF;
                    ml = -1; mr = -1; mp = -1;
                    for (kk = 0; kk < npairs; kk = kk + 1) begin
                        if (crc_l_fin == golden_crc[2*kk])   ml = kk;
                        if (crc_r_fin == golden_crc[2*kk+1]) mr = kk;
                        if (crc_p_fin == golden_pseudo_crc[kk]) mp = kk;
                    end
                    $display("FRAME disp=%0d t_ps=%0t left_crc=%08x right_crc=%08x pair_l=%0d pair_r=%0d nonblack_pseudo=%0d nonblack_other=%0d lowbit_err=%0d pix_l=%0d pix_r=%0d active_pixels=%0d nb_l=%0d nb_r=%0d pseudo_crc=%08x pair_p=%0d pix_p=%0d",
                             disp_frame, $time, crc_l_fin, crc_r_fin, ml, mr,
                             nonblack_pseudo, nonblack_other, lowbit_err, pix_l, pix_r, active_pixels, nb_l, nb_r,
                             crc_p_fin, mp, pix_p);
                    if ($test$plusargs("DUMP_MISMATCH") && !dbg_dumped && (nb_l > 0 || nb_r > 0)) begin
                        dbg_dumped = 1;
                        fpath = $sformatf("%0s/dbg_left.hex", job_dir);
                        fd = $fopen(fpath, "w");
                        if (fd != 0) begin for (ii = 0; ii < IMG_PIX; ii = ii + 1) $fwrite(fd, "%04h\n", cap_l[ii]); $fclose(fd); end
                        fpath = $sformatf("%0s/dbg_right.hex", job_dir);
                        fd = $fopen(fpath, "w");
                        if (fd != 0) begin for (ii = 0; ii < IMG_PIX; ii = ii + 1) $fwrite(fd, "%04h\n", cap_r[ii]); $fclose(fd); end
                        $display("DBG_DUMPED t_ps=%0t", $time);
                    end
                    if (ml == mr && ml >= 0 && nonblack_pseudo == 0 && nonblack_other == 0 &&
                        lowbit_err == 0 && pix_l == IMG_PIX && pix_r == IMG_PIX &&
                        active_pixels == DISP_PIX) begin
                        if (!pair_seen[ml]) $display("PAIR_SEEN pair=%0d t_ps=%0t disp=%0d", ml, $time, disp_frame);
                        pair_seen[ml] = 1'b1;
                        if (dump_caps && !pair_dumped[ml]) begin
                            fpath = $sformatf("%0s/cap_left_%0d.hex", job_dir, ml);
                            fd = $fopen(fpath, "w");
                            if (fd != 0) begin
                                for (ii = 0; ii < IMG_PIX; ii = ii + 1) $fwrite(fd, "%04h\n", cap_l[ii]);
                                $fclose(fd);
                            end else $display("E2E_WARN cannot open %0s", fpath);
                            fpath = $sformatf("%0s/cap_right_%0d.hex", job_dir, ml);
                            fd = $fopen(fpath, "w");
                            if (fd != 0) begin
                                for (ii = 0; ii < IMG_PIX; ii = ii + 1) $fwrite(fd, "%04h\n", cap_r[ii]);
                                $fclose(fd);
                            end else $display("E2E_WARN cannot open %0s", fpath);
                            pair_dumped[ml] = 1'b1;
                        end
                    end
                    // ---- M2 full_stub: raw pair tracking is independent of the pseudo region ----
                    if (full_en) begin
                        // "settled" frame: last pair shown on raw AND pseudo, every region complete
                        // (some frames during compute have black lines -> incomplete; not settled)
                        last_full_ok = (ml == mr && ml == npairs-1 && mp == npairs-1 &&
                                        nonblack_other == 0 && lowbit_err == 0 &&
                                        pix_l == IMG_PIX && pix_r == IMG_PIX && pix_p == IMG_PIX &&
                                        active_pixels == DISP_PIX);
                        if (ml == mr && ml >= 0 && nonblack_other == 0 && lowbit_err == 0 &&
                            pix_l == IMG_PIX && pix_r == IMG_PIX && pix_p == IMG_PIX &&
                            active_pixels == DISP_PIX) begin
                            if (!pair_seen[ml]) $display("PAIR_SEEN pair=%0d t_ps=%0t disp=%0d pseudo_pair=%0d", ml, $time, disp_frame, mp);
                            pair_seen[ml] = 1'b1;
                            if (dump_caps && !pair_dumped[ml]) begin
                                dump_cap_hex(ml, 2'd0);
                                dump_cap_hex(ml, 2'd1);
                                pair_dumped[ml] = 1'b1;
                            end
                        end
                        if (mp >= 0) begin
                            if (!pseudo_seen[mp]) $display("PSEUDO_SEEN pair=%0d t_ps=%0t disp=%0d", mp, $time, disp_frame);
                            pseudo_seen[mp] = 1'b1;
                            if (dump_caps && !pseudo_dumped[mp]) begin
                                dump_cap_hex(mp, 2'd2);
                                pseudo_dumped[mp] = 1'b1;
                            end
                        end
                    end
                    $display("DBG frame=%0d ev_good=%0d/%0d ev_bad=%0d/%0d dma_err=%0d/%0d starve=%0d/%0d dma1_st=%0d beat_idx=%0d dma1_seq=%0d slot=%0d bad_q=%0d marker_valid=%0d dvp1_next=%0d capt=%0d dvp1_pix=%0d line=%0d beat=%0d ovf=%0d mgr_latest1=%0d/%0d mgr_dholdL=%0d/%0d",
                             disp_frame, cg1, cg2, cb1, cb2, ce1, ce2, cs1, cs2,
                             dut.u_cam1_dma.st, dut.u_cam1_dma.beat_idx, dut.u_cam1_dma.seq_q, dut.u_cam1_dma.slot_q,
                             dut.u_cam1_dma.bad_q, dut.u_cam1_dma.marker_valid,
                             dut.u_cam1_dvp.next_idx, dut.u_cam1_dvp.capturing, dut.u_cam1_dvp.pix_cnt,
                             dut.u_cam1_dvp.line_cnt, dut.u_cam1_dvp.beat_cnt, dut.u_cam1_dvp.ovf,
                             dut.u_frame_mgr.latest1_valid, dut.u_frame_mgr.latest1,
                             dut.u_frame_mgr.dhold_vl, dut.u_frame_mgr.dhold_l);
                    $display("CNT frame=%0d arhs=%0d rhs=%0d fetch_busy=%0d ready_tog=%0d m5aw=%0d ic_busy=%0d hist=%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
                             disp_frame, cnt_arhs, cnt_rhs, cnt_busy, cnt_ready_to, cnt_m5aw, cnt_icbusy,
                             h0,h1,h2,h3,h4,h5,h6,h7);
                    $display("DBG2 f_fst=%0d f_cur=%0d f_prep=%0d f_reg=%0d f_el2=%0d f_bl2=%h f_ready=%b f_err=%0d disp_en_l=%0d disp_l_base=%h disp_l_slot=%0d",
                             dut.u_disp_fetch.fst, dut.u_disp_fetch.cur_line, dut.u_disp_fetch.prepared_line,
                             dut.u_disp_fetch.reg_idx, dut.u_disp_fetch.el2, dut.u_disp_fetch.bl2,
                             dut.u_disp_fetch.ready_tog, dut.u_disp_fetch.err,
                             dut.disp_en_l, dut.disp_raw_l_base, dut.hold_slot_l);
                    $display("DBG3 ic_arv=%b ic_arr=%b m4_arv=%b m4_arr=%b ddr_arv=%b ddr_arr=%b ddr_arid=%h ddr_arlen=%0d m4_araddr=%h m1arv=%b m2arv=%b m3arv=%b",
                             dut.ic_arvalid, dut.ic_arready, dut.m4_arvalid, dut.m4_arready,
                             dut.ddr_arvalid, dut.ddr_arready, dut.ddr_arid, dut.ddr_arlen,
                             dut.m4_araddr, dut.m1_arvalid, dut.m2_arvalid, dut.m3_arvalid);
                    report_ddr_frame(disp_frame);
                    disp_frame = disp_frame + 1;
                    frame_open = 1'b0;
                    if ($test$plusargs("EARLY_STOP") && disp_frame >= 2) begin
                        $display("DBG_EARLY_STOP frames=%0d", disp_frame);
                        $finish;
                    end
                end
            end
        end
    end

    // ------------------------------------------------------------------
    // E2E dual-camera DVP feed controller (step mode)
    // ------------------------------------------------------------------
    task automatic dvp_set_both(input [7:0] l, input [7:0] r);
        begin
            cmr_1_din <= l; cmr_2_din <= r;
        end
    endtask

    // M2 full_stub: dump one captured region (0=left raw, 1=right raw, 2=pseudo) as 1 pixel/line hex.
    task automatic dump_cap_hex(input integer k, input [1:0] which);
        integer i2, fd2;
        string fp;
        begin
            case (which)
                2'd0:    fp = $sformatf("%0s/cap_left_%0d.hex", job_dir, k);
                2'd1:    fp = $sformatf("%0s/cap_right_%0d.hex", job_dir, k);
                default: fp = $sformatf("%0s/cap_pseudo_%0d.hex", job_dir, k);
            endcase
            fd2 = $fopen(fp, "w");
            if (fd2 != 0) begin
                for (i2 = 0; i2 < IMG_PIX; i2 = i2 + 1) begin
                    if (which == 2'd0)      $fwrite(fd2, "%04h\n", cap_l[i2]);
                    else if (which == 2'd1) $fwrite(fd2, "%04h\n", cap_r[i2]);
                    else                    $fwrite(fd2, "%04h\n", cap_p[i2]);
                end
                $fclose(fd2);
            end else $display("E2E_WARN cannot open %0s", fp);
        end
    endtask

    // ------------------------------------------------------------------
    // M2 full_stub: rect (CORR) verification at each rect_done.
    // The real soc_rect_engine writes CORR_L/CORR_R gray (307200 B) + rect-valid mask
    // (38400 B at +0x4B000) planes to DDR (hwsim AXI_RAM = dut.I_ips_ddr_top.u_ram.mem,
    // 32 bytes per 256-bit word, byte j = bits [8j+7:8j]).  At every rect_done pulse
    // (one per processed pair, in pair order) the TB reads the four planes directly
    // from the RAM model and logs zlib CRC32 of the exact byte streams.  Python
    // compares them with the identity-LUT rect golden (gray = RGB565->gray8 formula,
    // mask valid for x<639 && y<479).  RECT pair=k is the k-th completed pair.
    // ------------------------------------------------------------------
    function automatic [31:0] crc32_ddr_region(input [29:0] base, input integer nbytes);
        reg [31:0] c;
        reg [255:0] w;
        integer i, j, wbase;
        begin
            c = 32'hFFFF_FFFF;
            wbase = base >> 5;
            i = 0;
            while (i < nbytes) begin
                w = dut.I_ips_ddr_top.u_ram.mem[wbase + (i >> 5)];
                for (j = 0; j < 32; j = j + 1) begin
                    if (i < nbytes) c = crc32_byte(c, w[j*8 +: 8]);
                    i = i + 1;
                end
            end
            crc32_ddr_region = c ^ 32'hFFFF_FFFF;
        end
    endfunction

    always @(posedge dbg_aclk) begin
        if (full_en && (dut.rect_done === 1'b1)) begin
            $display("RECT pair=%0d t_ps=%0t gray_l_crc=%08x mask_l_crc=%08x gray_r_crc=%08x mask_r_crc=%08x",
                     rect_evt, $time,
                     crc32_ddr_region(30'h0080_0000, 307200), crc32_ddr_region(30'h0084_B000, 38400),
                     crc32_ddr_region(30'h0088_0000, 307200), crc32_ddr_region(30'h008C_B000, 38400));
            rect_evt = rect_evt + 1;
        end
    end

    // M2 full: in +PSEUDO_AUTOCRC mode (full_rtl, real SGM RTL) the expected pseudo CRC of
    // the n-th committed pair is read from the PSEUDO slot the pseudo writer just finished
    // (cur_pseudo_base, 307200 RGB565 pixels = 614400 bytes, little-endian = DDR byte order).
    // This verifies the display path (slot -> display -> TMDS -> capture) and the pseudo
    // lag/convergence rule without assuming a formula for the SGM result words.
    always @(posedge dbg_aclk) begin : pseudo_commit_mon
        reg [31:0] pcrc;
        if (full_en && auto_pseudo_crc && (dut.sink_done === 1'b1)) begin
            pcrc = crc32_ddr_region(dut.cur_pseudo_base, 614400);
            golden_pseudo_crc[pc_evt] = pcrc;
            $display("PSEUDO_COMMIT pair=%0d t_ps=%0t base=%08x crc=%08x", pc_evt, $time, dut.cur_pseudo_base, pcrc);
            pc_evt = pc_evt + 1;
        end
    end

    initial begin : e2e_main
        integer k, r, i, cur_pair, frames_sent;
        reg [15:0] pl, pr;
        if ($test$plusargs("E2E")) begin
            if (!$value$plusargs("NPAIRS=%d", npairs)) npairs = 3;
            if (npairs < 1) npairs = 1;
            if (npairs > MAX_PAIRS) npairs = MAX_PAIRS;
            dump_caps = 1'b1;
            if ($test$plusargs("NO_DUMP")) dump_caps = 1'b0;
            if ($value$plusargs("JOB_DIR=%s", job_dir)) begin
                $display("E2E_LOAD npairs=%0d job_dir=%0s", npairs, job_dir);
                $readmemh($sformatf("%0s/frames_left.hex", job_dir), limg, 0, npairs*IMG_PIX-1);
                $readmemh($sformatf("%0s/frames_right.hex", job_dir), rimg, 0, npairs*IMG_PIX-1);
                $readmemh($sformatf("%0s/golden_crc.hex", job_dir), golden_crc, 0, 2*npairs-1);
                if (full_en && !auto_pseudo_crc) begin
                    $readmemh($sformatf("%0s/golden_pseudo.hex", job_dir), golden_pseudo_crc, 0, npairs-1);
                    $display("E2E_FULL golden_pseudo: P0=%08x P1=%08x P2=%08x P3=%08x",
                             golden_pseudo_crc[0], golden_pseudo_crc[1], golden_pseudo_crc[2], golden_pseudo_crc[3]);
                end else if (full_en) begin
                    $display("E2E_FULL PSEUDO_AUTOCRC: expected pseudo CRCs are taken from the committed PSEUDO slots");
                end
            end else begin
                $display("E2E_FATAL no JOB_DIR plusarg");
                $finish;
            end
            $display("E2E_CRC golden: L0=%08x R0=%08x L1=%08x R1=%08x", golden_crc[0], golden_crc[1], golden_crc[2], golden_crc[3]);

            // wait camera init + ddr/pll/reset ready
            wait (dut.cam1_init_done === 1'b1 && dut.cam2_init_done === 1'b1);
            wait (dut.ddr_init_done === 1'b1 && dut.pll_sys_lock === 1'b1 && dut.pll_disp_lock === 1'b1);
            repeat (64) @(posedge cmr_1_pclk);
            $display("E2E_INIT cam_done at t_ps=%0t ddr_init_done=%b", $time, dut.ddr_init_done);

            // 10 warm-up frames: vref pulses only (capture ignores data before warm-up count)
            for (k = 0; k < 10; k = k + 1) begin
                cmr_1_vref <= 1'b1; cmr_2_vref <= 1'b1;
                repeat (8) @(posedge cmr_1_pclk);
                cmr_1_vref <= 1'b0; cmr_2_vref <= 1'b0;
                repeat (8) @(posedge cmr_1_pclk);
            end

            // Closed-loop step mode via continuous streaming:
            // keep sending whole 640x480 DVP frames; a pair is repeated until it was observed
            // on HDMI; only then do the following frames switch to the next pair. Never pause
            // the DVP stream (soc_cam_dma would hold the single-outstanding AXI interconnect
            // open waiting for W data, starving display fetch -> deadlock).
            cur_pair = 0; frames_sent = 0;
            cmr_1_vref <= 1'b1; cmr_2_vref <= 1'b1;
            repeat (4) @(posedge cmr_1_pclk);
            while (1) begin
                while (cur_pair < npairs - 1 && pair_seen[cur_pair]) cur_pair = cur_pair + 1;
                for (r = 0; r < 480; r = r + 1) begin
                    cmr_1_href <= 1'b1; cmr_2_href <= 1'b1;
                    for (i = 0; i < 640; i = i + 1) begin
                        pl = limg[cur_pair*IMG_PIX + r*640 + i];
                        pr = rimg[cur_pair*IMG_PIX + r*640 + i];
                        cmr_1_din <= pl[15:8]; cmr_2_din <= pr[15:8];
                        @(posedge cmr_1_pclk);
                        cmr_1_din <= pl[7:0]; cmr_2_din <= pr[7:0];
                        @(posedge cmr_1_pclk);
                    end
                    cmr_1_href <= 1'b0; cmr_2_href <= 1'b0;
                    repeat (8) @(posedge cmr_1_pclk);
                end
                frames_sent = frames_sent + 1;
                $display("E2E_FRAME_SENT k=%0d n=%0d t_ps=%0t seen=%b", cur_pair, frames_sent, $time,
                         {pair_seen[3], pair_seen[2], pair_seen[1], pair_seen[0]});
                // vblank, then next vref rise: emits EOF for this frame and starts the next frame
                cmr_1_vref <= 1'b0; cmr_2_vref <= 1'b0;
                repeat (16) @(posedge cmr_1_pclk);
                cmr_1_vref <= 1'b1; cmr_2_vref <= 1'b1;
                repeat (4) @(posedge cmr_1_pclk);
                if (full_en ? (pair_seen[npairs-1] && pseudo_seen[npairs-1] && last_full_ok) : pair_seen[npairs-1]) begin
                    $display("E2E_ALL_SEEN t_ps=%0t frames_sent=%0d", $time, frames_sent);
                    break;
                end
            end
            cmr_1_vref <= 1'b0; cmr_2_vref <= 1'b0;
            repeat (16) @(posedge cmr_1_pclk);
            repeat (32) @(posedge cmr_1_pclk);
            begin : e2e_fin
                integer ok, bad, qok, qbad;
                ok = 1;
                for (k = 0; k < npairs; k = k + 1) if (!pair_seen[k]) ok = 0;
                bad = 0;
                for (k = 0; k < npairs; k = k + 1) if (!pair_dumped[k] && dump_caps) bad = bad + 1;
                if (ok) $display("CHECK e2e_all_pairs_displayed PASS");
                else begin errors = errors + 1; $display("CHECK e2e_all_pairs_displayed FAIL"); end
                if (full_en) begin
                    qok = 1; qbad = 0;
                    for (k = 0; k < npairs; k = k + 1) if (!pseudo_seen[k]) qok = 0;
                    for (k = 0; k < npairs; k = k + 1) if (!pseudo_dumped[k] && dump_caps) qbad = qbad + 1;
                    if (qok) $display("CHECK e2e_pseudo_all_pairs_displayed PASS");
                    else begin errors = errors + 1; $display("CHECK e2e_pseudo_all_pairs_displayed FAIL"); end
                end
                $display("E2E_DONE pairs_seen=%b dumped=%b frames=%0d errors=%0d at %0t",
                         {pair_seen[3], pair_seen[2], pair_seen[1], pair_seen[0]},
                         {pair_dumped[3], pair_dumped[2], pair_dumped[1], pair_dumped[0]},
                         disp_frame, errors, $time);
                if (full_en) begin
                    $display("FULL_DONE pseudo_seen=%b pseudo_dumped=%b rect_events=%0d sgm_ready=%0d",
                             {pseudo_seen[3], pseudo_seen[2], pseudo_seen[1], pseudo_seen[0]},
                             {pseudo_dumped[3], pseudo_dumped[2], pseudo_dumped[1], pseudo_dumped[0]},
                             rect_evt, dut.sgm_ready);
                    $display("FULL_STATS t_ps=%0t sgm_ready=%0d lut_valid=%0d rect_done=%0d sgm_started=%0d sgm_done=%0d paired=%0d rej_window=%0d drop_busy=%0d drop_superseded=%0d aborts=%0d raw_starve=%0d bus_err=%0d err_flags=%04x br_err_flags=%02x rect_err=%0d sink_err=%0d in_dma_err=%0d disp_err=%0d bus_err_level=%0d sgm_err_level=%0d status_bits=%b",
                             $time, dut.sgm_ready, dut.lut_valid, dut.u_stats.st_rect_done, dut.u_stats.st_sgm_started, dut.u_stats.st_sgm_done,
                             dut.u_stats.st_paired, dut.u_stats.st_rej_window, dut.u_stats.st_drop_busy, dut.u_stats.st_drop_superseded,
                             dut.u_stats.st_aborts, dut.u_stats.st_raw_starve, dut.u_stats.st_bus_err, dut.u_stats.err_flags,
                             dut.br_err_flags, dut.rect_err, dut.sink_err, dut.in_dma_err, dut.disp_err, dut.bus_err_level, dut.sgm_err_level,
                             dut.cmd_status_bits);
                end
            end
            report_ddr_totals();
            $finish;
        end
    end

    // ---------------- optional M2 debug probes (+DBG_BRIDGE) ----------------
    initial begin : dbg_bridge_probe
        if ($test$plusargs("DBG_BRIDGE")) begin
            #100000;   // 100 us
            $display("DBG_BRIDGE t_ps=%0t sgm_ready=%b br_err=%02x busy=%b state=%0d inited=%b e_state=%0d cmd_sent=%b tmo=%0d cmd_done=%b cmd_rdata=%08x",
                     $time, dut.sgm_ready, dut.br_err_flags, dut.br_busy, dut.u_sgm_bridge.state,
                     dut.u_sgm_bridge.inited, dut.u_sgm_bridge.e_state, dut.u_sgm_bridge.cmd_sent,
                     dut.u_sgm_bridge.tmo, dut.u_sgm_bridge.cmd_done, dut.u_sgm_bridge.cmd_rdata);
            $display("DBG_BRIDGE awaddr=%02x awvalid=%b awready=%b wdata=%08x wvalid=%b wready=%b bvalid=%b bready=%b bresp=%b araddr=%02x arvalid=%b arready=%b rvalid=%b rready=%b rdata=%08x rresp=%b",
                     dut.br_awaddr, dut.br_awvalid, dut.br_awready, dut.br_wdata, dut.br_wvalid, dut.br_wready,
                     dut.br_bvalid, dut.br_bready, dut.br_bresp, dut.br_araddr, dut.br_arvalid, dut.br_arready,
                     dut.br_rvalid, dut.br_rready, dut.br_rdata, dut.br_rresp);
            $display("DBG_SEQ t_ps=%0t qst=%0d fill_done_q=%b lut_valid=%b lut_busy=%b sgm_ready=%b sgmr_1=%b sgmr_2=%b rect_busy=%b in_dma_busy=%b sink_busy=%b brbusy_1=%b brbusy_2=%b seq_busy=%b compute_enabled=%b",
                     $time, dut.qst, dut.fill_done_q, dut.lut_valid, dut.lut_busy, dut.sgm_ready, dut.sgmr_1, dut.sgmr_2,
                     dut.rect_busy, dut.in_dma_busy, dut.sink_busy, dut.brbusy_1, dut.brbusy_2, dut.seq_busy, dut.cmd_compute_enabled);
            #900000;   // 1 ms
            $display("DBG_SEQ t_ps=%0t qst=%0d fill_done_q=%b lut_valid=%b lut_busy=%b sgm_ready=%b sgmr_2=%b rect_busy=%b in_dma_busy=%b sink_busy=%b brbusy_2=%b seq_busy=%b",
                     $time, dut.qst, dut.fill_done_q, dut.lut_valid, dut.lut_busy, dut.sgm_ready, dut.sgmr_2,
                     dut.rect_busy, dut.in_dma_busy, dut.sink_busy, dut.brbusy_2, dut.seq_busy);
            #4000000;  // 5 ms
            $display("DBG_SEQ t_ps=%0t qst=%0d fill_done_q=%b fill_busy=%b fill_err=%b lut_valid=%b lut_busy=%b lut_err_hdr=%b lut_err_crc=%b sgm_ready=%b sgmr_2=%b rect_busy=%b in_dma_busy=%b sink_busy=%b brbusy_2=%b seq_busy=%b cand=%b",
                     $time, dut.qst, dut.fill_done_q, dut.fill_busy, dut.fill_err, dut.lut_valid, dut.lut_busy, dut.lut_err_hdr, dut.lut_err_crc,
                     dut.sgm_ready, dut.sgmr_2, dut.rect_busy, dut.in_dma_busy, dut.sink_busy, dut.brbusy_2, dut.seq_busy, dut.mgr_cand_valid);
            #13000000; // 18 ms
            $display("DBG_SEQ t_ps=%0t qst=%0d fill_done_q=%b lut_valid=%b sgm_ready=%b sgmr_2=%b rect_busy=%b in_dma_busy=%b sink_busy=%b brbusy_2=%b seq_busy=%b cand=%b",
                     $time, dut.qst, dut.fill_done_q, dut.lut_valid, dut.sgm_ready, dut.sgmr_2,
                     dut.rect_busy, dut.in_dma_busy, dut.sink_busy, dut.brbusy_2, dut.seq_busy, dut.mgr_cand_valid);
            #15000000; // 33 ms
            $display("DBG_SEQ t_ps=%0t qst=%0d fill_done_q=%b lut_valid=%b sgm_ready=%b sgmr_2=%b rect_busy=%b in_dma_busy=%b sink_busy=%b brbusy_2=%b seq_busy=%b cand=%b",
                     $time, dut.qst, dut.fill_done_q, dut.lut_valid, dut.sgm_ready, dut.sgmr_2,
                     dut.rect_busy, dut.in_dma_busy, dut.sink_busy, dut.brbusy_2, dut.seq_busy, dut.mgr_cand_valid);
        end
    end

    // ---------------- watchdog ----------------
    initial begin : watchdog
        longint wd_ns;
        if (!$value$plusargs("WATCHDOG_NS=%d", wd_ns)) begin
            if ($test$plusargs("E2E")) wd_ns = 64'd400000000;   // 400 ms sim default (e2e_raw)
            else                       wd_ns = 64'd7000000;     //   7 ms sim (boot_check)
        end
        #(wd_ns);
        $display("SOCLINK_WATCHDOG t=%0t", $time);
        report_ddr_totals();
        $finish;
    end

`ifdef WAVE_TRACE
    // Optional waveform capture (only compiled when -DWAVE_TRACE is passed; see wave_gui.sh).
    // The dump starts at WAVE_START_NS (so we can capture only the interesting window), goes
    // to WAVE_FILE (default /dev/shm = RAM tmpfs, not saved to disk) and optionally stops the
    // simulation at WAVE_END_NS.
    string wave_file;
    longint wave_start_ns, wave_end_ns;
    initial begin : wave_trace_start
        if (!$value$plusargs("WAVE_FILE=%s", wave_file)) wave_file = "/dev/shm/soclink_wave.fst";
        if (!$value$plusargs("WAVE_START_NS=%d", wave_start_ns)) wave_start_ns = 0;
        if (wave_start_ns > 0) #(wave_start_ns);
        $dumpfile(wave_file);
        $dumpvars(0, tb_soc_link);
        $display("SOCLINK_WAVE_START file=%0s t_ps=%0t", wave_file, $time);
    end
    initial begin : wave_trace_stop
        if ($value$plusargs("WAVE_END_NS=%d", wave_end_ns)) begin
            if (wave_end_ns > 0) begin
                #(wave_end_ns);
                $display("SOCLINK_WAVE_END t_ps=%0t", $time);
                $finish;
            end
        end
    end
`endif

endmodule
