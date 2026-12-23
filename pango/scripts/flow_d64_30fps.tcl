set_arch -family Logos2 -device PG2L50H -speedgrade -5 -package FBG484
add_design "C:/pds_sgm_d64_2025b/rtl/sgm_pkg.sv"
add_design "C:/pds_sgm_d64_2025b/rtl/sdp_ram.sv"
add_design "C:/pds_sgm_d64_2025b/rtl/census_5x5_stream.sv"
add_design "C:/pds_sgm_d64_2025b/rtl/census_5x5_stream_fpga.sv"
add_design "C:/pds_sgm_d64_2025b/rtl/sgm_core.sv"
add_design "C:/pds_sgm_d64_2025b/rtl/sgm_backend.sv"
add_design "C:/pds_sgm_d64_2025b/rtl/sgm_backend_fpga.sv"
add_design "C:/pds_sgm_d64_2025b/rtl/sgm_pango_ram_pango.sv"
add_design "C:/pds_sgm_d64_2025b/rtl/sgm_pango_ram_2clk_pango.sv"
add_design "C:/pds_sgm_d64_2025b/rtl/sgm_async_fifo.sv"
add_design "C:/pds_sgm_d64_2025b/rtl/sgm_datapath.sv"
add_design "C:/pds_sgm_d64_2025b/rtl/sgm_axil_ctrl.sv"
add_design "C:/pds_sgm_d64_2025b/rtl/sgm_axil_top.sv"
add_design "C:/pds_sgm_d64_2025b/ip/ipm2l_sdpram_v1_10_sgm_sdp_w41.v"
add_design "C:/pds_sgm_d64_2025b/ip/sgm_sdp_w41.v"
add_design "C:/pds_sgm_d64_2025b/ip/ipm2l_sdpram_v1_10_sgm_sdp_w17.v"
add_design "C:/pds_sgm_d64_2025b/ip/sgm_sdp_w17.v"
add_design "C:/pds_sgm_d64_2025b/ip/ipm2l_sdpram_v1_10_sgm_sdp_w28.v"
add_design "C:/pds_sgm_d64_2025b/ip/sgm_sdp_w28.v"
add_design "C:/pds_sgm_d64_2025b/ip/ipm2l_sdpram_v1_10_sgm_sdp_w58.v"
add_design "C:/pds_sgm_d64_2025b/ip/sgm_sdp_w58.v"
add_design "C:/pds_sgm_d64_2025b/ip/ipm2l_sdpram_v1_10_sgm_rowbuf_ip.v"
add_design "C:/pds_sgm_d64_2025b/ip/sgm_rowbuf_ip.v"
add_design "C:/pds_sgm_d64_2025b/ip/ipm2l_sdpram_v1_10_sgm_fifo_in.v"
add_design "C:/pds_sgm_d64_2025b/ip/sgm_fifo_in.v"
add_design "C:/pds_sgm_d64_2025b/ip/ipm2l_sdpram_v1_10_sgm_fifo_out.v"
add_design "C:/pds_sgm_d64_2025b/ip/sgm_fifo_out.v"
add_constraint "C:/pds_sgm_d64_2025b/constraint/sgm_axil_62m5.fdc"
add_constraint "C:/pds_sgm_d64_2025b/constraint/sgm_axil_62m5_pins.fdc"
compile -top_module {sgm_axil_top} -system_verilog
synthesize -ads -selected_syn_tool_opt 2
dev_map -packing_io
pnr -report_timing
report_timing
gen_bit_stream
gen_netlist
report_power
