// ====== AutoVSP Script =====
// Generated for multi-module bench: rgb2gray, sgm_data_engine
read -v ../RTL/rgb2gray.sv
read -v ../RTL/signal_sync.sv
read -v ../RTL/sgm_data_engine.sv
set -simulate tb_rgb2gray -to rgb2gray
set -simulate precision 1ns/1ps
add -port clk -to rgb2gray
add -port rst_n -to rgb2gray
add -port per_vga_vsync -to rgb2gray
add -port per_vga_hsync -to rgb2gray
add -port per_vga_r -to rgb2gray
add -port per_vga_g -to rgb2gray
add -port per_vga_b -to rgb2gray
add -port post_vga_vsync -to rgb2gray
add -port post_vga_hsync -to rgb2gray
add -port post_vga_gray -to rgb2gray
add -reg vsync_pipe -to rgb2gray
add -reg hsync_pipe -to rgb2gray
add -reg r_temp -to rgb2gray
add -reg g_temp -to rgb2gray
add -reg b_temp -to rgb2gray
add -reg gray_sum -to rgb2gray
add -port rst_n -to sgm_data_engine
add -port pix_clk -to sgm_data_engine
add -port cmr_1_pix_fifo_wr_wl -to sgm_data_engine
add -port cmr_2_pix_fifo_wr_wl -to sgm_data_engine
add -port camera_1_rd_de -to sgm_data_engine
add -port camera_1_rd_data -to sgm_data_engine
add -port camera_1_rd_req -to sgm_data_engine
add -port camera_2_rd_de -to sgm_data_engine
add -port camera_2_rd_data -to sgm_data_engine
add -port camera_2_rd_req -to sgm_data_engine
add -port vsync -to sgm_data_engine
add -port href -to sgm_data_engine
add -port l_r_chn -to sgm_data_engine
add -port l_g_chn -to sgm_data_engine
add -port l_b_chn -to sgm_data_engine
add -port r_r_chn -to sgm_data_engine
add -port r_g_chn -to sgm_data_engine
add -port r_b_chn -to sgm_data_engine
add -port cmr_1_rd_buf_ofst -to sgm_data_engine
add -port cmr_2_rd_buf_ofst -to sgm_data_engine
add -port axi_clk -to sgm_data_engine
add -port axi_ar_id -to sgm_data_engine
add -port axi_ar_len -to sgm_data_engine
add -port axi_araddr -to sgm_data_engine
add -port axi_araddr_valid -to sgm_data_engine
add -port axi_araddr_ready -to sgm_data_engine
add -port axi_rd_id -to sgm_data_engine
add -port axi_rlast -to sgm_data_engine
add -reg cnt_h -to sgm_data_engine
add -reg cnt_v -to sgm_data_engine
add -wire in_h_valid -to sgm_data_engine
add -wire in_v_valid -to sgm_data_engine
add -reg in_vsync -to sgm_data_engine
add -reg in_href -to sgm_data_engine
add -reg in_href_dly -to sgm_data_engine
add -reg in_vsync_dly -to sgm_data_engine
add -reg cmr_disp_valid -to sgm_data_engine
add -reg cmr_disp_valid_dly -to sgm_data_engine
add -reg cmr_rd_cnt -to sgm_data_engine
add -reg cmr_rd_cnt_dly -to sgm_data_engine
add -reg camera_1_rd_data_reg -to sgm_data_engine
add -reg camera_2_rd_data_reg -to sgm_data_engine
add -reg l_pix_disp_pre -to sgm_data_engine
add -reg l_pix_disp -to sgm_data_engine
add -reg r_pix_disp_pre -to sgm_data_engine
add -reg r_pix_disp -to sgm_data_engine
add -wire vsync_axi_synced -to sgm_data_engine
add -reg vsync_axi_synced_reg -to sgm_data_engine
add -reg cur_state -to sgm_data_engine
add -reg nex_state -to sgm_data_engine
add -wire frame_req_end_flag -to sgm_data_engine
add -reg cmr_1_burst_cnt -to sgm_data_engine
add -reg cmr_2_burst_cnt -to sgm_data_engine
add -wire cmr_1_wr_end_flag -to sgm_data_engine
add -wire cmr_2_wr_end_flag -to sgm_data_engine
add -reg clk -to tb_rgb2gray
add -reg rst_n -to tb_rgb2gray
add -reg per_vga_vsync -to tb_rgb2gray
add -reg per_vga_hsync -to tb_rgb2gray
add -reg per_vga_r -to tb_rgb2gray
add -reg per_vga_g -to tb_rgb2gray
add -reg per_vga_b -to tb_rgb2gray
add -wire post_vga_vsync -to tb_rgb2gray
add -wire post_vga_hsync -to tb_rgb2gray
add -wire post_vga_gray -to tb_rgb2gray
add -instance rgb2gray -instname dut_0 -to tb_rgb2gray
add -reg rst_n -to tb_rgb2gray
add -reg pix_clk -to tb_rgb2gray
add -reg cmr_1_pix_fifo_wr_wl -to tb_rgb2gray
add -reg cmr_2_pix_fifo_wr_wl -to tb_rgb2gray
add -reg camera_1_rd_de -to tb_rgb2gray
add -reg camera_1_rd_data -to tb_rgb2gray
add -wire camera_1_rd_req -to tb_rgb2gray
add -reg camera_2_rd_de -to tb_rgb2gray
add -reg camera_2_rd_data -to tb_rgb2gray
add -wire camera_2_rd_req -to tb_rgb2gray
add -wire vsync -to tb_rgb2gray
add -wire href -to tb_rgb2gray
add -wire l_r_chn -to tb_rgb2gray
add -wire l_g_chn -to tb_rgb2gray
add -wire l_b_chn -to tb_rgb2gray
add -wire r_r_chn -to tb_rgb2gray
add -wire r_g_chn -to tb_rgb2gray
add -wire r_b_chn -to tb_rgb2gray
add -reg cmr_1_rd_buf_ofst -to tb_rgb2gray
add -reg cmr_2_rd_buf_ofst -to tb_rgb2gray
add -reg axi_clk -to tb_rgb2gray
add -wire axi_ar_id -to tb_rgb2gray
add -wire axi_ar_len -to tb_rgb2gray
add -wire axi_araddr -to tb_rgb2gray
add -wire axi_araddr_valid -to tb_rgb2gray
add -reg axi_araddr_ready -to tb_rgb2gray
add -reg axi_rd_id -to tb_rgb2gray
add -reg axi_rlast -to tb_rgb2gray
add -instance sgm_data_engine -instname dut_1 -to tb_rgb2gray
add -clock clk 10ns 50 -to tb_rgb2gray
add -reset rst_n 0 100ns -to tb_rgb2gray
connect sgm_data_engine rst_n -to rgb2gray rst_n
connect sgm_data_engine pix_clk -to rgb2gray clk
connect sgm_data_engine l_r_chn -to rgb2gray per_vga_r
connect sgm_data_engine l_g_chn -to rgb2gray per_vga_g
connect sgm_data_engine l_b_chn -to rgb2gray per_vga_b
connect sgm_data_engine vsync -to rgb2gray per_vga_vsync
connect sgm_data_engine href -to rgb2gray per_vga_hsync
task -define test_task -to tb_rgb2gray
task -edit test_task -code "task test_task;
    output integer outcome;
    // input rst_n;  // from sgm_data_engine
    // input pix_clk;  // from sgm_data_engine
    // input [7:0] cmr_1_pix_fifo_wr_wl;  // from sgm_data_engine
    // input [7:0] cmr_2_pix_fifo_wr_wl;  // from sgm_data_engine
    // input camera_1_rd_de;  // from sgm_data_engine
    // input camera_1_rd_data;  // from sgm_data_engine
    // input camera_2_rd_de;  // from sgm_data_engine
    // input camera_2_rd_data;  // from sgm_data_engine
    // input cmr_1_rd_buf_ofst;  // from sgm_data_engine
    // input cmr_2_rd_buf_ofst;  // from sgm_data_engine
    // input axi_clk;  // from sgm_data_engine
    // input axi_araddr_ready;  // from sgm_data_engine
    // input axi_rd_id;  // from sgm_data_engine
    // input axi_rlast;  // from sgm_data_engine
    // input clk;  // from rgb2gray
    // input rst_n;  // from rgb2gray
    // input per_vga_vsync;  // from rgb2gray
    // input per_vga_hsync;  // from rgb2gray
    // input [7:0] per_vga_r;  // from rgb2gray
    // input [7:0] per_vga_g;  // from rgb2gray
    // input [7:0] per_vga_b;  // from rgb2gray
    begin
        outcome = 0;  // 0=fail, 1=pass
        // TODO: write test logic here
	#1000 outcome = 1;
    end
endtask"
task -sequence test_task -interval 0
coverage -enable -module sgm_data_engine -type statement branch condition toggle
coverage -enable -module rgb2gray -type statement branch condition toggle
generate -all
