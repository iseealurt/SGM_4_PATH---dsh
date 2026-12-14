//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: Iseealurt
// 
// Create Date: 2026-05-11 11:50
// Design Name:  
// Module Name: VESA_AXI
// Project Name: 
// Target Devices: Pango
// Tool Versions: 
// Description: 
// 本模块为片内数VESA协议转Simlified AXI4协议专用，请勿用于片外接口     
// 
// Dependencies: 
// ipcore : fifo_256b6d fifo_24d6d
//   (self-written replacements in RTL/sgm_fifo_legacy.sv, same port names)
// Revision:
// SystemVerilog migration of VESA_AXI_v_3_0.v: module/port/parameter names
// and AXI write channel timing unchanged.
// 
//                       
//                                  
//////////////////////////////////////////////////////////////////////////////////
module VESA_AXI #(
	parameter   AXI_ADDR_WIDTH 		= 28			,  
				AXI_DATA_WIDTH      = 256			, 
                MEM_DQ_WIDTH       	= 32    		,
                WIDTH             	= 12'd640		,
                HEIGHT              = 12'd480		,
				PIXEL_DATA_WIDTH    = 8				,
				INPUT_DATA_WIDTH	= 8				,
				AXI_ID 				= 4'b0001		,
				AXI_LEN_WIDTH  	 	= 4		         
)(
	input 	logic 							rst_n				,
	
	input 	logic 							pclk				,
	input 	logic 	[INPUT_DATA_WIDTH-1:0]	din					,
	input 	logic 							href				,
	input 	logic							vref				,
	
	input 	logic 	[AXI_ADDR_WIDTH-1:0]	write_buffer_offset	,
	
	input	logic 							axi_clk				,
	output 	logic 	[AXI_ADDR_WIDTH-1:0]	axi_awaddr			,
	input 	logic 							axi_awready			,
	output 	logic 							axi_awvalid			,
	output 	logic 	[3:0]					axi_awid			,
	output 	logic 	[3:0]					axi_awlen			,
	
	input 	logic 	[3:0]					axi_wid				,
	input 	logic 							axi_wready			,
	input 	logic 							axi_wlast			,
	output 	logic 	[MEM_DQ_WIDTH*8-1:0]	axi_wdata			,
	output 	logic 	[MEM_DQ_WIDTH-1:0]		axi_wstrb
);
	//--------------- dvp data receive layer ---------------
	localparam 	COL_CNT_MAX_VAL	= WIDTH;
	localparam 	COL_CNT_WIDTH	= $clog2(COL_CNT_MAX_VAL);	
	logic 								fifo_rst;
	logic 	[23:0]						afifo_din;
	logic 								afifo_wrreq;
	logic 								dfifo_wrreq;
	logic 								dfifo_full, afifo_full;
	logic  	[15:0]						axi_addr_cal;

	logic 								vref_pose;
	logic								vref_dly;

	logic 	[AXI_DATA_WIDTH-1:0]		burst_data_reg;
	// synthesis PAP_MARK_DEBUG="true"
	logic 	[COL_CNT_WIDTH-1:0]			col_cnt;
	
	assign vref_pose = vref && !vref_dly;
	assign fifo_rst = !rst_n || vref_pose;
	
	always_ff @(posedge pclk) begin
		if(!rst_n) begin
			vref_dly <= 1'b0;
		end
		else begin
			vref_dly <= vref;
		end
	end
	
	logic 							afifo_wr_en;
	logic 							dfifo_wr_en;
	logic        					pix_valid_flag;

	always_ff @(posedge pclk) begin
		if(!rst_n) begin
			col_cnt <= {COL_CNT_WIDTH{1'b0}};
		end
		else begin
			if(vref_pose) begin
				col_cnt <= {COL_CNT_WIDTH{1'b0}};
			end
			else if(pix_valid_flag) begin
				col_cnt <= col_cnt + 1'b1;
			end
			else begin
				col_cnt <= {COL_CNT_WIDTH{1'b0}};
			end
		end
	end
	
	function automatic integer fn_get_burst_len(input integer value);
				logic found;
				integer i;
				begin
					fn_get_burst_len = 1;
					found = 1'b0;
					for (i = {AXI_LEN_WIDTH{1'b1}} + 1'b1; i >= 1; i = i - 1) begin
						if (!found && (value % i == 0)) begin
							fn_get_burst_len = i;
							found = 1'b1;
						end
					end
				end
	endfunction

	localparam  PIXEL_DATA_BYTE_NUM	= (INPUT_DATA_WIDTH/8) + ((INPUT_DATA_WIDTH % 8 > 0) ? 1 : 0 );
	// data counter and shift register
	localparam  SHIFT_REG_WIDTH = 1 << ($clog2(INPUT_DATA_WIDTH));
	
	logic [SHIFT_REG_WIDTH-1:0] shift_reg_din;
	
	assign shift_reg_din = {{(SHIFT_REG_WIDTH-INPUT_DATA_WIDTH){1'b0}},din};

	always_ff @(posedge pclk) begin
		if(!rst_n) begin
			burst_data_reg <= {AXI_DATA_WIDTH{1'b0}};
		end
		else begin
			if(href) begin
				burst_data_reg <= {burst_data_reg[AXI_DATA_WIDTH-9:0],shift_reg_din};
			end
		end
	end

	always_ff @(posedge pclk) begin
		if(!rst_n) begin
			pix_valid_flag <= 1'b0;
		end
		else begin
			pix_valid_flag <= href;
		end
	end

	localparam SINGLE_LINE_REQ_VALUE = WIDTH * 8 / AXI_DATA_WIDTH;
	localparam AXI_WLEN  = fn_get_burst_len(SINGLE_LINE_REQ_VALUE);
	localparam DFIFO_WR_EN_VALUE = AXI_DATA_WIDTH / SHIFT_REG_WIDTH;
	localparam DFIFO_WR_EN_WIDTH = $clog2(DFIFO_WR_EN_VALUE);
	localparam AFIFO_WR_EN_VALUD = DFIFO_WR_EN_VALUE * AXI_WLEN;
	localparam AFIFO_WR_EN_WIDTH = $clog2(AFIFO_WR_EN_VALUD);

	assign afifo_wr_en = col_cnt[AFIFO_WR_EN_WIDTH-1:0] == AFIFO_WR_EN_VALUD - 1 && !afifo_full && pix_valid_flag;
	assign dfifo_wr_en = col_cnt[DFIFO_WR_EN_WIDTH-1:0] == DFIFO_WR_EN_VALUE - 1 && !dfifo_full && pix_valid_flag;
	localparam	AXI_ADDR_STEP_VAL = AXI_DATA_WIDTH*AXI_WLEN/MEM_DQ_WIDTH;

	always_ff @(posedge pclk) begin
		if(!rst_n) begin
			axi_addr_cal <= 0;
		end
		else begin	
			if(vref_pose) begin
				axi_addr_cal <= 0;
			end
			else if(afifo_wr_en) begin
				axi_addr_cal <= axi_addr_cal + 1'b1;
			end
		end
	end
	
	//由于地址计算的组合逻辑比较深所以需要打一拍
	logic 	[MEM_DQ_WIDTH*8-1:0]	dfifo_din;
	always_ff @(posedge pclk) begin
		if(!rst_n) begin
			afifo_din <= 'd0;
			afifo_wrreq <= 'd0;
			dfifo_wrreq <= 'd0;
			dfifo_din <= 'd0;
		end
		else begin
			afifo_din <= axi_addr_cal * AXI_ADDR_STEP_VAL;
			afifo_wrreq <= afifo_wr_en;
			dfifo_wrreq <= dfifo_wr_en;
			dfifo_din <= burst_data_reg;
		end
	end

	//--------------- AXI bus write address and data control channel ---------------

	parameter 	IDLE 		= 2'b00	, ADDR_SEND = 2'b01		, 
				DATA_SEND 	= 2'b11	, DATA_END 	= 2'b10		;
	
	logic 	[1:0]			axi_cur_st,axi_nex_st;
	
	logic 					afifo_rdreq,dfifo_rdreq;
	logic 					afifo_den_n,dfifo_den_n;
	logic 	[7:0]			afifo_rd_wl,dfifo_rd_wl;
	logic 	[23:0]			afifo_do;
	logic 	[MEM_DQ_WIDTH*8-1:0] dfifo_do;
	logic 					axi_send_en;
	logic					axi_send_en_reg;
	
	assign	axi_wdata = dfifo_do;
	assign 	axi_wstrb = {MEM_DQ_WIDTH{1'b1}};
	assign	axi_send_en = !afifo_den_n && !dfifo_den_n && dfifo_rd_wl >= AXI_WLEN;
	assign	afifo_rdreq = axi_awvalid && axi_awready;
	assign	dfifo_rdreq = axi_wready && axi_wid == AXI_ID;
	
	// Original RTL had no reset on this register; an explicit reset avoids X
	// while keeping the same post-reset behaviour.
	always_ff @(posedge axi_clk) begin
		if(!rst_n) begin
			axi_send_en_reg <= 1'b0;
		end
		else begin
			axi_send_en_reg <= axi_send_en;
		end
	end
	// 3-stage state machine of AXI bus control
	always_comb begin
		axi_nex_st = axi_cur_st;
		case(axi_cur_st) 
			IDLE: 		begin 
				if (axi_send_en_reg) axi_nex_st = ADDR_SEND;
				else axi_nex_st = IDLE;
			end
			ADDR_SEND:	begin 
				if (afifo_rdreq) axi_nex_st = DATA_SEND;
				else axi_nex_st = ADDR_SEND;
			end
			DATA_SEND:	begin 
				if (axi_wlast) axi_nex_st = DATA_END;
				else axi_nex_st = DATA_SEND;
			end
			DATA_END:		begin 
				axi_nex_st = IDLE;
			end
			default:	begin
				axi_nex_st = IDLE;
			end
		endcase
	end
	
	always_ff @(posedge axi_clk) begin
		if(!rst_n) begin
			axi_cur_st <= IDLE;
		end
		else begin
			axi_cur_st <= axi_nex_st;
		end
	end
	
	always_ff @(posedge axi_clk) begin
		if(!rst_n) begin
			axi_awvalid <= 1'b0;
			axi_awid   <=4'd0;
			axi_awlen <= 4'd0;
			axi_awaddr <= 'd0;
		end
		else begin
			if (axi_cur_st == ADDR_SEND) begin
				if(axi_awvalid && axi_awready) begin
					axi_awvalid <= 1'b0;
					axi_awid   <=4'd0;
					axi_awlen <= 4'd0;
					axi_awaddr <= 'd0;
				end
				else begin
					axi_awvalid <= 1'b1;
					axi_awid   <= AXI_ID;
					axi_awlen <=  AXI_WLEN - 4'd1;
					axi_awaddr <= {4'd0,afifo_do} + write_buffer_offset;
				end
			end
			else begin 
				axi_awvalid <= 1'b0;
				axi_awid   <=4'd0;
				axi_awlen <= 4'd0;
				axi_awaddr <= 'd0;
			end
		end
	end
	
	//fifo instance (self-written replacements, see sgm_fifo_legacy.sv)
	fifo_256b6d dfifo (
		.wr_data		(dfifo_din		),    	// input [255:0]
		.wr_en			(dfifo_wrreq	),   	// input
		.wr_clk			(pclk			),   	// input
		.full			(dfifo_full		),    	// output
		.wr_rst			(fifo_rst		),   	// input
		.almost_full	(				),   	// output
		.wr_water_level	(				),   	// output [6:0]
		.rd_data		(dfifo_do		),  	// output [255:0]
		.rd_en			(dfifo_rdreq	),   	// input
		.rd_clk			(axi_clk		),  	// input
		.empty			(dfifo_den_n	),   	// output
		.rd_rst			(fifo_rst		),     	// input
		.almost_empty	(				),		// output
		.rd_water_level	(dfifo_rd_wl	)     	// output [6:0]
	);

	fifo_24b6d afifo (
		.wr_data		(afifo_din		), 		// input [23:0]
		.wr_en			(afifo_wrreq	), 		// input
		.wr_clk			(pclk			),		// input
		.full			(afifo_full		),  	// output
		.wr_rst			(fifo_rst		),		// input
		.almost_full	(				),      // output
		.rd_data		(afifo_do		), 		// output [23:0]
		.rd_en			(afifo_rdreq	),   	// input
		.rd_clk			(axi_clk		), 		// input
		.empty			(afifo_den_n	),		// output
		.rd_rst			(fifo_rst		),		// input
		.almost_empty	(				)     	// output
	);
	
endmodule
