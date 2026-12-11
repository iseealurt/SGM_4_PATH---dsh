//============================================================================
// cmr1 为左摄像头输入，cmr2 为右摄像头输入，本模块计算左视差图
// 输入：两个摄像头的 census 序列，要求 vsync_fifo 不为空时，
// 输出：int16 格式的视差。
//
// 4 路径 SGM 方向约定（路径方向指"上一个像素相对当前像素的位置"）：
//   Lr0 : 水平左向  (r, c-1)        —— 用寄存器保存，随扫描流水自然递推
//   Lr1 : 左上对角 (r-1, c-1)       —— 共享双端口 RAM 行缓冲（分时复用）
//   Lr2 : 垂直向上  (r-1, c)        —— 共享双端口 RAM 行缓冲（分时复用）
//   Lr3 : 右上对角 (r-1, c+1)       —— 共享双端口 RAM 行缓冲（分时复用）
// 边界处 prev 向量按全 0 处理（Lr = C）。
//
// 关键路径优化：
//   * Lr1/Lr2/Lr3 三个方向按 stage4/stage6 时隙分时访问同一块 sdp_ram，
//     地址空间为 {path_id, bank, col}，RAM 实例由 3 块减少为 1 块。
//   * 聚合 cost 向量最小值、Lr0 prev 最小值、WTA 最小值均从 D 级串行
//     优先链改为 log2(D) 级两两比较树；4 选 1 R_min 改为两级两两比较。
//     上述树均使用 <= 比较，平局取较小 index，与原串行 < 链语义一致。
//============================================================================
module sgm_new_4#(
    parameter   CONFIDENCE_THRE      =   1       ,
    parameter   SGM_P1               =   3       ,
    parameter   SGM_P2               =   24      ,
    parameter   IMG_WIDTH            =   640     ,
    parameter   IMG_HEIGHT           =   480     ,
    parameter   MAX_MATCH_DEPTH_WIDTH =  5       ,
    localparam  MAX_MATCH_DEPTH      =   (1<<MAX_MATCH_DEPTH_WIDTH)      ,
    localparam  CENSUS_WIDTH         =   24      ,
    localparam  DISPARITY_WIDTH      =   16      ,
    localparam  CONFIDENCE_WIDTH     =   8       ,
    localparam  SGM_LR_WIDTH         =   6       ,
    localparam  SGM_INVALID_COST     =   48
)(
    input   wire                            sgm_clk                 ,
    input   wire                            rst_n                   ,

    input   wire                            cmr_vsync_fifo_empty    ,
    input   wire                            cmr1_line_fifo_empty    ,
    input   wire    [CENSUS_WIDTH-1:0]      cmr1_census             ,

    input   wire                            cmr2_line_fifo_empty    ,
    input   wire    [CENSUS_WIDTH-1:0]      cmr2_census             ,

    output  wire                            cmr_vsync_fifo_rd_en    ,
    output  wire                            cmr_census_fifo_rd_en   ,

    output  reg                             disparity_vsync         ,
    output  reg                             disparity_hsync         ,
    output  reg                             disparity_href          ,
    output  reg    [DISPARITY_WIDTH-1:0]    disparity
);
    // ===================== 计数器提前声明用于控制状态机 =====================
    localparam ROW_CNT_WIDTH = $clog2(IMG_HEIGHT);
    localparam COL_CNT_WIDTH = $clog2(IMG_WIDTH);
    reg [ROW_CNT_WIDTH-1:0] row_cnt;
    reg [COL_CNT_WIDTH-1:0] col_cnt;

    // ===================== 控制信号的延迟链 =====================
    localparam DELAY_CHAIN_VALUE = 13;
    wire sgm_vsync;
    wire sgm_hsync;

    reg [DELAY_CHAIN_VALUE-1:0] vsync_delay_chain;
    reg [DELAY_CHAIN_VALUE-1:0] hsync_delay_chain;

    always@(posedge sgm_clk) begin
        if(!rst_n) begin
            vsync_delay_chain <= {DELAY_CHAIN_VALUE{1'b0}};
            hsync_delay_chain <= {DELAY_CHAIN_VALUE{1'b0}};
        end
        else begin
            vsync_delay_chain <= {vsync_delay_chain[DELAY_CHAIN_VALUE-2:0],sgm_vsync};
            hsync_delay_chain <= {hsync_delay_chain[DELAY_CHAIN_VALUE-2:0],sgm_hsync};
        end
    end

    // ===================== SGM control state machine =====================
    localparam STATE_VALUE  = 4         ;
    localparam IDLE         = 4'b0001   ;
    localparam FRAME_START  = 4'b0010   ;
    localparam FRAME_BUSY   = 4'b0100   ;
    localparam FRAME_END    = 4'b1000   ;

    reg [STATE_VALUE-1:0] curr_state;
    reg [STATE_VALUE-1:0] next_state;

    always@(*) begin
        next_state = curr_state;
        case(curr_state)
            IDLE:begin
                if(!cmr_vsync_fifo_empty) begin
                    next_state = FRAME_START;
                end
            end
            FRAME_START:begin
                if(cmr_vsync_fifo_rd_en) begin
                    next_state = FRAME_BUSY;
                end
            end
            FRAME_BUSY:begin
                if(col_cnt == IMG_WIDTH - 1 && row_cnt == IMG_HEIGHT - 1) begin
                    next_state = FRAME_END;
                end
            end
            FRAME_END:begin
                if(!vsync_delay_chain[DELAY_CHAIN_VALUE-2] &&
                    vsync_delay_chain[DELAY_CHAIN_VALUE-1]) begin
                    next_state = IDLE;
                end
            end
            default:begin
                next_state = IDLE;
            end
        endcase
    end

    always@(posedge sgm_clk) begin
        if(!rst_n) begin
            curr_state <= IDLE;
        end
        else begin
            curr_state <= next_state;
        end
    end

    assign sgm_vsync = curr_state == FRAME_BUSY;
    assign sgm_hsync = sgm_vsync && col_cnt == IMG_WIDTH - 1;

    localparam LR_NUM = 4;
    localparam LR_NUM_CNT_WIDTH = $clog2(LR_NUM);

    reg [LR_NUM_CNT_WIDTH-1:0] lr_num_cnt; // 脉动计算控制器
    reg lr_num_cnt_en;

    always@(posedge sgm_clk) begin
        if(!rst_n) begin
            lr_num_cnt <= {LR_NUM_CNT_WIDTH{1'b0}};
            lr_num_cnt_en <= 1'b0;
        end
        else begin
            if(curr_state == IDLE) begin
                lr_num_cnt <= {LR_NUM_CNT_WIDTH{1'b0}};
                lr_num_cnt_en <= 1'b0;
            end
            else if(curr_state == FRAME_BUSY) begin
                lr_num_cnt <= lr_num_cnt == LR_NUM - 1'b1 ? {LR_NUM_CNT_WIDTH{1'b0}} : lr_num_cnt + 1'b1;
                lr_num_cnt_en <= lr_num_cnt == LR_NUM - 1'b1 ? 1'b1 : lr_num_cnt_en;
                // 需要计数器空转一轮，FIFO内的数据才会被读出
            end
        end
    end

    // ===================== 计算部分控制信号延迟链 =====================
    localparam PIPELINE_DELAY_NUM = 13;
    wire [LR_NUM-1:0] lr_en_flag;
    reg [PIPELINE_DELAY_NUM-1:0] lr_en_delay_chain[LR_NUM-1:0];

    genvar lr_i;
    generate
        begin: define_lr_en_flag
            for (lr_i = 0; lr_i < LR_NUM ; lr_i = lr_i + 1 ) begin
                assign lr_en_flag[lr_i] = lr_num_cnt_en && lr_num_cnt == lr_i;
            end
        end
        begin: define_lr_en_delay_chain
            for (lr_i = 0; lr_i < LR_NUM ; lr_i = lr_i + 1 ) begin
                always @(posedge sgm_clk) begin
                    if(!rst_n) begin
                        lr_en_delay_chain[lr_i] <= {PIPELINE_DELAY_NUM{1'b0}};
                    end
                    else begin
                        lr_en_delay_chain[lr_i] <=
                            {lr_en_delay_chain[lr_i][PIPELINE_DELAY_NUM-2:0],lr_en_flag[lr_i]};
                    end
                end
            end
        end
    endgenerate

    // ===================== Census FIFO 的读取逻辑设置 =====================
    assign cmr_vsync_fifo_rd_en = curr_state == FRAME_START;
    // 对齐后续的计算部分，保证数据不遗漏
    assign cmr_census_fifo_rd_en = !cmr1_line_fifo_empty && !cmr2_line_fifo_empty &&
                                   curr_state == FRAME_BUSY && lr_num_cnt == 1;


    // ===================== row counter and col counter =====================
    always @(posedge sgm_clk) begin
        if(!rst_n) begin
            row_cnt <= 0;
            col_cnt <= 0;
        end
        else begin
            // 计算流转时才计数
            if(cmr_vsync_fifo_rd_en) begin
                row_cnt <= 0;
                col_cnt <= 0;
            end
            else begin
                if(lr_num_cnt_en && lr_num_cnt == LR_NUM - 1'b1) begin
                    col_cnt <= col_cnt == IMG_WIDTH - 1 ? 0 : col_cnt + 1'b1;
                    if(col_cnt == IMG_WIDTH - 1) begin
                        row_cnt <= row_cnt + 1'b1;
                    end
                    if(row_cnt >= IMG_HEIGHT) begin
                        $display("@ %0t , [ERROR][SGM] row_cnt overflowed @ %0d",$time,row_cnt);
                    end
                end
                else begin
                    col_cnt <= col_cnt;
                end
            end
        end
    end

    // ===================== SGM 算法核心 =====================
    reg [CENSUS_WIDTH-1:0]  xor_window[MAX_MATCH_DEPTH-1:0];
    reg [CENSUS_WIDTH-1:0]  cmr1_census_reg;
    integer i;
    always@(posedge sgm_clk) begin : xor_window_generate
        if(!rst_n) begin
            cmr1_census_reg <= {CENSUS_WIDTH{1'b0}};
            for(i=0;i<MAX_MATCH_DEPTH;i=i+1) begin
                xor_window[i] <= {CENSUS_WIDTH{1'b0}};
            end
        end
        else begin
            if(lr_en_delay_chain[0][0]) begin
                cmr1_census_reg <= cmr1_census;
                xor_window[0] <= cmr2_census;
                for(i=1;i<MAX_MATCH_DEPTH;i=i+1) begin
                    xor_window[i] <= xor_window[i-1];
                end
            end
        end
    end

    // Stage 1 : xor_outcome
    reg [CENSUS_WIDTH-1:0] xor_outcome[MAX_MATCH_DEPTH-1:0];
    always@(posedge sgm_clk) begin : xor_computation
        if(!rst_n) begin
            for(i=0;i<MAX_MATCH_DEPTH;i=i+1) begin
                xor_outcome[i] <= {CENSUS_WIDTH{1'b0}};
            end
        end
        else begin
            if(lr_en_delay_chain[0][1]) begin
                for(i=0;i<MAX_MATCH_DEPTH;i=i+1) begin
                    xor_outcome[i] <= xor_window[i] ^ cmr1_census_reg;
                end
            end
        end
    end

    // Stage 2 : 对 24 位的 census 结果进行基于 LUT6 的第一次 popcount
    localparam POPCOUNT_REG_NUM = CENSUS_WIDTH / 6 * MAX_MATCH_DEPTH;
    localparam GROUP_PER_DISP = CENSUS_WIDTH / 6;
    localparam POPCOUNT_S2_WIDTH = $clog2(CENSUS_WIDTH);
    localparam COST_WIDTH = $clog2(SGM_INVALID_COST) + 1;

    reg     [2:0] popcount_s1[POPCOUNT_REG_NUM-1:0];
    integer j;
    always @(posedge sgm_clk) begin : hamming_popcount_s1
        if(!rst_n) begin
            for(i = 0; i < POPCOUNT_REG_NUM; i = i + 1) begin
                popcount_s1[i] <= 3'd0;
            end
        end
        else begin
            if(lr_en_delay_chain[0][2]) begin
                for(i = 0; i < MAX_MATCH_DEPTH; i = i + 1) begin
                    for(j = 0; j < GROUP_PER_DISP; j = j + 1) begin
                        case (xor_outcome[i][j*6 +: 6])
                            6'b000000: popcount_s1[i*GROUP_PER_DISP + j] <= 3'd0;
                            6'b000001,
                            6'b000010,
                            6'b000100,
                            6'b001000,
                            6'b010000,
                            6'b100000: popcount_s1[i*GROUP_PER_DISP + j] <= 3'd1;

                            6'b000011,
                            6'b000101,
                            6'b000110,
                            6'b001001,
                            6'b001010,
                            6'b001100,
                            6'b010001,
                            6'b010010,
                            6'b010100,
                            6'b011000,
                            6'b100001,
                            6'b100010,
                            6'b100100,
                            6'b101000,
                            6'b110000: popcount_s1[i*GROUP_PER_DISP + j] <= 3'd2;

                            6'b000111,
                            6'b001011,
                            6'b001101,
                            6'b001110,
                            6'b010011,
                            6'b010101,
                            6'b010110,
                            6'b011001,
                            6'b011010,
                            6'b011100,
                            6'b100011,
                            6'b100101,
                            6'b100110,
                            6'b101001,
                            6'b101010,
                            6'b101100,
                            6'b110001,
                            6'b110010,
                            6'b110100,
                            6'b111000: popcount_s1[i*GROUP_PER_DISP + j] <= 3'd3;

                            6'b001111,
                            6'b010111,
                            6'b011011,
                            6'b011101,
                            6'b011110,
                            6'b100111,
                            6'b101011,
                            6'b101101,
                            6'b101110,
                            6'b110011,
                            6'b110101,
                            6'b110110,
                            6'b111001,
                            6'b111010,
                            6'b111100: popcount_s1[i*GROUP_PER_DISP + j] <= 3'd4;

                            6'b011111,
                            6'b101111,
                            6'b110111,
                            6'b111011,
                            6'b111101,
                            6'b111110: popcount_s1[i*GROUP_PER_DISP + j] <= 3'd5;

                            6'b111111: popcount_s1[i*GROUP_PER_DISP + j] <= 3'd6;

                            default: popcount_s1[i*GROUP_PER_DISP + j] <= 3'd0;
                        endcase
                    end
                end
            end
        end
    end

    // Stage 3 : popcount 第二级(两两相加) + 左视差掩码生成
    // 左视差图掩码约束: col_cnt >= d 时视差 d 有效，否则填充 SGM_INVALID_COST
    reg [POPCOUNT_S2_WIDTH-1:0] popcount_s2[MAX_MATCH_DEPTH-1:0][(GROUP_PER_DISP/2)-1:0];
    reg [COL_CNT_WIDTH-1:0] hamming_valid_mask_col_cnt;

    // 掩码列计数器：每个 stage4 数据眼递增一次并保持，帧起始（vsync 延迟链上升沿）复位
    always@(posedge sgm_clk) begin
        if(!rst_n) begin
            hamming_valid_mask_col_cnt <= 0;
        end
        else begin
            if(vsync_delay_chain[3] && !vsync_delay_chain[4]) begin
                hamming_valid_mask_col_cnt <= 0;
            end
            else if(lr_en_delay_chain[0][4]) begin
                hamming_valid_mask_col_cnt <= hamming_valid_mask_col_cnt == IMG_WIDTH - 1 ?
                                              {COL_CNT_WIDTH{1'b0}} : hamming_valid_mask_col_cnt + 1'b1;
            end
        end
    end

    // 每个视差独立的有效掩码（组合逻辑）
    reg hamming_dist_valid_mask[MAX_MATCH_DEPTH-1:0];
    always @(*) begin
        for(i=0; i<MAX_MATCH_DEPTH; i=i+1) begin
            hamming_dist_valid_mask[i] = (hamming_valid_mask_col_cnt >= i);
        end
    end

    always @(posedge sgm_clk) begin
        if(!rst_n) begin
            for(i=0;i<MAX_MATCH_DEPTH;i=i+1)
                for(j=0;j<GROUP_PER_DISP/2;j=j+1)
                    popcount_s2[i][j] <= 0;
        end
        else begin
            if(lr_en_delay_chain[0][3]) begin
                for(i=0;i<MAX_MATCH_DEPTH;i=i+1) begin
                    for(j=0;j<GROUP_PER_DISP/2;j=j+1) begin
                        popcount_s2[i][j] <= popcount_s1[i*GROUP_PER_DISP + 2*j]
                                           + popcount_s1[i*GROUP_PER_DISP + 2*j + 1];
                    end
                end
            end
        end
    end

    // Stage 4 : 最终汉明距离计算（带掩码）
    reg [COST_WIDTH-1:0] hamming_dist[MAX_MATCH_DEPTH-1:0];
    always @(posedge sgm_clk) begin : hamming_dist_compute
        if(!rst_n) begin
            for(i=0;i<MAX_MATCH_DEPTH;i=i+1)
                hamming_dist[i] <= SGM_INVALID_COST;
        end
        else begin
            if(lr_en_delay_chain[0][4]) begin
                for(i=0;i<MAX_MATCH_DEPTH;i=i+1) begin
                    hamming_dist[i] <= hamming_dist_valid_mask[i]
                                     ? popcount_s2[i][0] + popcount_s2[i][1]
                                     : SGM_INVALID_COST;
                end
            end
        end
    end


    // ===================== stage 5-10 ：代价聚合 =====================
    // 行列计数器声明：stage4 数据眼对应的像素坐标
    reg [ROW_CNT_WIDTH-1:0] lr_aggregation_stg_4_row_cnt;
    reg [COL_CNT_WIDTH-1:0] lr_aggregation_stg_4_col_cnt;

    // stage4 像素坐标的一、二级延迟（每个 stage4 数据眼移位一次）
    //   col_d1 : stage5/6/7 时隙期间为当前像素列
    //   col_d2 : path3 在 stage9 写回时仍为当前像素列
    reg [COL_CNT_WIDTH-1:0] stage4_col_d1;
    reg [COL_CNT_WIDTH-1:0] stage4_col_d2;
    reg [ROW_CNT_WIDTH-1:0] stage4_row_d1;
    reg [ROW_CNT_WIDTH-1:0] stage4_row_d2;

    // ===================== 代价聚合变量声明 =====================
    localparam LR_MAX_VAL = SGM_P2 * 2;
    localparam LR_WIDTH = $clog2(LR_MAX_VAL) + 1;
    localparam SUM_WIDTH = LR_WIDTH + $clog2(LR_NUM);

    // Lr0 : 水平左向，用寄存器递推
    reg [LR_WIDTH-1:0] Lr0_prev[MAX_MATCH_DEPTH-1:0];
    reg [LR_WIDTH-1:0] Lr0_prev_min;

    // Lr1/Lr2/Lr3 : 行缓冲（自行编写的简单双端口 RAM，不使用厂商 IP）
    // 每个方向使用两页（prev-row / curr-row）乒乓存储：
    //   read  bank = 上一行的代价向量
    //   write bank = 当前行的代价向量
    // 行末（最后一个像素 path3 写回后）翻转 bank。这样可以正确支持
    // NW / N / NE 三个"来自上一行"的传播方向。
    localparam PATH_RAM_DW = LR_WIDTH * MAX_MATCH_DEPTH;
    localparam PATH_RAM_PATHS = LR_NUM - 1;            // Lr1/Lr2/Lr3 三个方向
    localparam SHARED_RAM_DEPTH = PATH_RAM_PATHS * 2 * IMG_WIDTH;
    localparam SHARED_RAM_AW = $clog2(SHARED_RAM_DEPTH);
    localparam [SHARED_RAM_AW-1:0] PATH_RAM_BANK_OFFSET = IMG_WIDTH[SHARED_RAM_AW-1:0];
    localparam [SHARED_RAM_AW-1:0] PATH_RAM_PATH_OFFSET = (2 * IMG_WIDTH);
    reg ram_row_bank;

    // Lr1/Lr2/Lr3 三个方向分时共享同一块简单双端口 RAM。
    // 地址空间按 {path_id, bank, col} 划分，深度 = 3 * 2 * IMG_WIDTH。
    reg  [SHARED_RAM_AW-1:0] lr1_wr_addr, lr2_wr_addr, lr3_wr_addr;
    reg                    lr1_wr_en,   lr2_wr_en,   lr3_wr_en;
    reg  [SHARED_RAM_AW-1:0] lr1_rd_addr, lr2_rd_addr, lr3_rd_addr;
    reg                    lr1_rd_en,   lr2_rd_en,   lr3_rd_en;

    reg  [SHARED_RAM_AW-1:0] shared_ram_wr_addr;
    reg  [SHARED_RAM_AW-1:0] shared_ram_rd_addr;
    reg                      shared_ram_wr_en;
    reg                      shared_ram_rd_en;
    wire [PATH_RAM_DW-1:0]   shared_ram_wr_data;
    wire [PATH_RAM_DW-1:0]   shared_ram_rd_data;

    // 列号统一扩展到共享 RAM 地址位宽，避免 10-bit 列号与
    // 12-bit bank/path 偏移量混合运算时出现表达式位宽歧义。
    wire [SHARED_RAM_AW-1:0] stage4_col_d1_ext =
        {{(SHARED_RAM_AW-COL_CNT_WIDTH){1'b0}}, stage4_col_d1};
    wire [SHARED_RAM_AW-1:0] stage4_col_d2_ext =
        {{(SHARED_RAM_AW-COL_CNT_WIDTH){1'b0}}, stage4_col_d2};

    wire [LR_WIDTH-1:0] lr1_rd_vec[MAX_MATCH_DEPTH-1:0];
    wire [LR_WIDTH-1:0] lr2_rd_vec[MAX_MATCH_DEPTH-1:0];
    wire [LR_WIDTH-1:0] lr3_rd_vec[MAX_MATCH_DEPTH-1:0];

    reg [SUM_WIDTH-1:0] Lr_sum[MAX_MATCH_DEPTH-1:0];

    // stage6 的组合输出（写 RAM / 更新 Lr0 寄存器的数据源）
    wire [LR_WIDTH-1:0] Lr_curr_stg6[MAX_MATCH_DEPTH-1:0];

    // 当前 stage5 时隙的方向选择（独热）
    wire [LR_NUM-1:0] lr_en_flag_stg5;
    wire [LR_NUM-1:0] lr_en_flag_stg6;
    wire [LR_NUM-1:0] lr_en_flag_stg7;
    assign lr_en_flag_stg5 = {lr_en_delay_chain[3][5],lr_en_delay_chain[2][5],
                              lr_en_delay_chain[1][5],lr_en_delay_chain[0][5]};
    assign lr_en_flag_stg6 = {lr_en_delay_chain[3][6],lr_en_delay_chain[2][6],
                              lr_en_delay_chain[1][6],lr_en_delay_chain[0][6]};
    assign lr_en_flag_stg7 = {lr_en_delay_chain[3][7],lr_en_delay_chain[2][7],
                              lr_en_delay_chain[1][7],lr_en_delay_chain[0][7]};

    // stage5 当前时隙选中的 Lr_prev 向量及其最小值
    reg [LR_WIDTH-1:0] path_prev[MAX_MATCH_DEPTH-1:0];
    wire [LR_WIDTH-1:0] path_prev_min;

    // 多级两两比较树：D 个 7-bit 值的最小值从串行链改为
    // log2(D) 级树形比较，缩短组合逻辑关键路径。
    localparam MIN_TREE_LEVELS = MAX_MATCH_DEPTH_WIDTH;
    wire [LR_WIDTH-1:0] lr0_prev_min_node [MIN_TREE_LEVELS:0][MAX_MATCH_DEPTH-1:0];
    wire [LR_WIDTH-1:0] lr0_curr_min_node [MIN_TREE_LEVELS:0][MAX_MATCH_DEPTH-1:0];
    wire [LR_WIDTH-1:0] path_prev_min_node [MIN_TREE_LEVELS:0][MAX_MATCH_DEPTH-1:0];

    // Lr0 当前寄存器向量的组合最小值
    wire [LR_WIDTH-1:0] lr0_prev_min_comb;

    // Lr_curr_stg6 的组合最小值（Lr0 更新时同步写入 prev_min 寄存器）
    wire [LR_WIDTH-1:0] lr0_curr_min_comb;

    generate
        begin: lr_cnt_update // 代价聚合控制流所用的计数器
            always @(posedge sgm_clk) begin
                if(!rst_n) begin
                    lr_aggregation_stg_4_row_cnt <= {ROW_CNT_WIDTH{1'b0}};
                    lr_aggregation_stg_4_col_cnt <= {COL_CNT_WIDTH{1'b0}};
                    stage4_col_d1 <= {COL_CNT_WIDTH{1'b0}};
                    stage4_col_d2 <= {COL_CNT_WIDTH{1'b0}};
                    stage4_row_d1 <= {ROW_CNT_WIDTH{1'b0}};
                    stage4_row_d2 <= {ROW_CNT_WIDTH{1'b0}};
                    ram_row_bank <= 1'b0;
                end
                else begin
                    if(vsync_delay_chain[3] && !vsync_delay_chain[4]) begin
                        lr_aggregation_stg_4_row_cnt <= {ROW_CNT_WIDTH{1'b0}};
                        lr_aggregation_stg_4_col_cnt <= {COL_CNT_WIDTH{1'b0}};
                        stage4_col_d1 <= {COL_CNT_WIDTH{1'b0}};
                        stage4_col_d2 <= {COL_CNT_WIDTH{1'b0}};
                        stage4_row_d1 <= {ROW_CNT_WIDTH{1'b0}};
                        stage4_row_d2 <= {ROW_CNT_WIDTH{1'b0}};
                        ram_row_bank <= 1'b0;
                    end
                    else begin
                        if(lr_en_delay_chain[0][4]) begin
                            // stage4 数据眼时刻的坐标在递增前正是当前像素坐标
                            stage4_col_d2 <= stage4_col_d1;
                            stage4_row_d2 <= stage4_row_d1;
                            stage4_col_d1 <= lr_aggregation_stg_4_col_cnt;
                            stage4_row_d1 <= lr_aggregation_stg_4_row_cnt;

                            lr_aggregation_stg_4_col_cnt <=
                                lr_aggregation_stg_4_col_cnt == IMG_WIDTH - 1'b1 ?
                                {COL_CNT_WIDTH{1'b0}} : lr_aggregation_stg_4_col_cnt + 1'b1;
                            if(lr_aggregation_stg_4_col_cnt == IMG_WIDTH - 1'b1) begin
                                lr_aggregation_stg_4_row_cnt <= lr_aggregation_stg_4_row_cnt + 1'b1;
                                if(lr_aggregation_stg_4_row_cnt >= IMG_HEIGHT) begin
                                    $display("@ %0t , [ERROR][SGM] lr_aggregation_stg_4_row_cnt overflowed @ %0d !!",
                                             $time,lr_aggregation_stg_4_row_cnt);
                                    $stop;
                                end
                            end
                        end

                        // 行末：最后一个像素 path3 写完当前行后翻转 RAM bank
                        if(lr_en_delay_chain[3][6] && stage4_col_d2 == IMG_WIDTH - 1) begin
                            ram_row_bank <= ~ram_row_bank;
                        end
                    end
                end
            end
        end

        begin: lr_ram_ctrl // 三路行缓冲 RAM 的读写控制
            // path1 : stage4N+5 读出 (r-1,c-1)，stage6 写入 (r,c)
            // path2 : stage4N+6 读出 (r-1,c  )，stage6 写入 (r,c)
            // path3 : stage4N+7 读出 (r-1,c+1)，stage6 写入 (r,c)
            always @(*) begin
                // stage4_col_d1 在 stage5/6/7 时隙期间保持当前像素列；
                // path3 的写发生在 stage4_col_d1 已更新为下一像素之后，故用 stage4_col_d2
                // 读地址指向上一行 bank，写地址指向当前行 bank。
                // 行缓冲地址 = bank * IMG_WIDTH + col。这里不能使用
                // {bank, col} 位拼接：当 IMG_WIDTH 不是 2 的幂时，
                // 位拼接产生 bank*2^COL_CNT_WIDTH 的偏移，会越过
                // MEM_DEPTH = 2*IMG_WIDTH，导致高列地址越界。
                // 每个方向的地址 = path_id*2W + bank*W + col，统一放到
                // 同一块 RAM 的 3 个地址段中分时访问。
                lr1_wr_addr = {SHARED_RAM_AW{1'b0}}
                            + (ram_row_bank ? PATH_RAM_BANK_OFFSET : {SHARED_RAM_AW{1'b0}})
                            + stage4_col_d1_ext;
                lr2_wr_addr = PATH_RAM_PATH_OFFSET
                            + (ram_row_bank ? PATH_RAM_BANK_OFFSET : {SHARED_RAM_AW{1'b0}})
                            + stage4_col_d1_ext;
                lr3_wr_addr = (2 * PATH_RAM_PATH_OFFSET)
                            + (ram_row_bank ? PATH_RAM_BANK_OFFSET : {SHARED_RAM_AW{1'b0}})
                            + stage4_col_d2_ext;

                lr1_wr_en = lr_en_delay_chain[1][6];
                lr2_wr_en = lr_en_delay_chain[2][6];
                lr3_wr_en = lr_en_delay_chain[3][6];

                lr1_rd_en = lr_en_delay_chain[1][4] && (stage4_col_d1 > 0);
                lr2_rd_en = lr_en_delay_chain[2][4];
                lr3_rd_en = lr_en_delay_chain[3][4] && (stage4_col_d1 < IMG_WIDTH - 1);

                lr1_rd_addr = {SHARED_RAM_AW{1'b0}}
                            + ((~ram_row_bank) ? PATH_RAM_BANK_OFFSET : {SHARED_RAM_AW{1'b0}})
                            + (stage4_col_d1_ext - {{(SHARED_RAM_AW-1){1'b0}}, 1'b1});
                lr2_rd_addr = PATH_RAM_PATH_OFFSET
                            + ((~ram_row_bank) ? PATH_RAM_BANK_OFFSET : {SHARED_RAM_AW{1'b0}})
                            + stage4_col_d1_ext;
                lr3_rd_addr = (2 * PATH_RAM_PATH_OFFSET)
                            + ((~ram_row_bank) ? PATH_RAM_BANK_OFFSET : {SHARED_RAM_AW{1'b0}})
                            + (stage4_col_d1_ext + {{(SHARED_RAM_AW-1){1'b0}}, 1'b1});

                // 共享 RAM 的写端口/读端口按方向时隙做 MUX。
                case (lr_en_flag_stg6[3:1])
                    3'b001:  shared_ram_wr_addr = lr1_wr_addr;
                    3'b010:  shared_ram_wr_addr = lr2_wr_addr;
                    3'b100:  shared_ram_wr_addr = lr3_wr_addr;
                    default: shared_ram_wr_addr = lr1_wr_addr;
                endcase
                shared_ram_wr_en = |lr_en_flag_stg6[3:1];

                case ({lr_en_delay_chain[3][4], lr_en_delay_chain[2][4],
                       lr_en_delay_chain[1][4]})
                    3'b001:  shared_ram_rd_addr = lr1_rd_addr;
                    3'b010:  shared_ram_rd_addr = lr2_rd_addr;
                    3'b100:  shared_ram_rd_addr = lr3_rd_addr;
                    default: shared_ram_rd_addr = lr1_rd_addr;
                endcase
                shared_ram_rd_en = lr1_rd_en | lr2_rd_en | lr3_rd_en;
            end

            // stage6 时刻的 Lr_curr 组合值打包为共享 RAM 写数据；
            // 共享 RAM 的读出数据在当前 stage5 时隙必然属于当前方向。
            genvar d_pack;
            for(d_pack = 0; d_pack < MAX_MATCH_DEPTH; d_pack = d_pack + 1) begin: pack_lr_ram_data
                assign shared_ram_wr_data[d_pack*LR_WIDTH +: LR_WIDTH] = Lr_curr_stg6[d_pack];

                assign lr1_rd_vec[d_pack] = shared_ram_rd_data[d_pack*LR_WIDTH +: LR_WIDTH];
                assign lr2_rd_vec[d_pack] = shared_ram_rd_data[d_pack*LR_WIDTH +: LR_WIDTH];
                assign lr3_rd_vec[d_pack] = shared_ram_rd_data[d_pack*LR_WIDTH +: LR_WIDTH];
            end
        end

        begin: min_trees // 三个 D 输入最小值树：log2(D) 级两两比较
            genvar mt_l, mt_n;

            for(mt_n = 0; mt_n < MAX_MATCH_DEPTH; mt_n = mt_n + 1) begin: lr0_prev_min_leaf
                assign lr0_prev_min_node[0][mt_n] = Lr0_prev[mt_n];
            end
            for(mt_l = 0; mt_l < MIN_TREE_LEVELS; mt_l = mt_l + 1) begin: lr0_prev_min_lv
                for(mt_n = 0; mt_n < (MAX_MATCH_DEPTH >> (mt_l + 1)); mt_n = mt_n + 1) begin: lr0_prev_min_nd
                    assign lr0_prev_min_node[mt_l+1][mt_n] =
                        (lr0_prev_min_node[mt_l][2*mt_n] <= lr0_prev_min_node[mt_l][2*mt_n+1]) ?
                         lr0_prev_min_node[mt_l][2*mt_n] : lr0_prev_min_node[mt_l][2*mt_n+1];
                end
            end

            for(mt_n = 0; mt_n < MAX_MATCH_DEPTH; mt_n = mt_n + 1) begin: lr0_curr_min_leaf
                assign lr0_curr_min_node[0][mt_n] = Lr_curr_stg6[mt_n];
            end
            for(mt_l = 0; mt_l < MIN_TREE_LEVELS; mt_l = mt_l + 1) begin: lr0_curr_min_lv
                for(mt_n = 0; mt_n < (MAX_MATCH_DEPTH >> (mt_l + 1)); mt_n = mt_n + 1) begin: lr0_curr_min_nd
                    assign lr0_curr_min_node[mt_l+1][mt_n] =
                        (lr0_curr_min_node[mt_l][2*mt_n] <= lr0_curr_min_node[mt_l][2*mt_n+1]) ?
                         lr0_curr_min_node[mt_l][2*mt_n] : lr0_curr_min_node[mt_l][2*mt_n+1];
                end
            end

            for(mt_n = 0; mt_n < MAX_MATCH_DEPTH; mt_n = mt_n + 1) begin: path_prev_min_leaf
                assign path_prev_min_node[0][mt_n] = path_prev[mt_n];
            end
            for(mt_l = 0; mt_l < MIN_TREE_LEVELS; mt_l = mt_l + 1) begin: path_prev_min_lv
                for(mt_n = 0; mt_n < (MAX_MATCH_DEPTH >> (mt_l + 1)); mt_n = mt_n + 1) begin: path_prev_min_nd
                    assign path_prev_min_node[mt_l+1][mt_n] =
                        (path_prev_min_node[mt_l][2*mt_n] <= path_prev_min_node[mt_l][2*mt_n+1]) ?
                         path_prev_min_node[mt_l][2*mt_n] : path_prev_min_node[mt_l][2*mt_n+1];
                end
            end

            assign lr0_prev_min_comb = lr0_prev_min_node[MIN_TREE_LEVELS][0];
            assign lr0_curr_min_comb = lr0_curr_min_node[MIN_TREE_LEVELS][0];
            // 无有效方向时隙时保持原实现的默认值 SGM_INVALID_COST。
            assign path_prev_min = (lr_en_flag_stg5 == 4'b0000) ?
                                   SGM_INVALID_COST[LR_WIDTH-1:0] :
                                   path_prev_min_node[MIN_TREE_LEVELS][0];
        end

        begin: lr_aggregation_unit // 代价聚合计算核心
            // stage5 时隙选择 prev 向量
            always @(*) begin
                for(i = 0; i < MAX_MATCH_DEPTH; i = i + 1) begin
                    path_prev[i] = {LR_WIDTH{1'b0}};
                end

                case(lr_en_flag_stg5)
                    4'b0001: begin // Lr0 : 水平左向 (r,c-1)
                        for(i = 0; i < MAX_MATCH_DEPTH; i = i + 1) begin
                            path_prev[i] = (stage4_col_d1 == 0) ?
                                           {LR_WIDTH{1'b0}} : Lr0_prev[i];
                        end
                    end
                    4'b0010: begin // Lr1 : 左上对角 (r-1,c-1)
                        for(i = 0; i < MAX_MATCH_DEPTH; i = i + 1) begin
                            path_prev[i] = ((stage4_row_d1 == 0) ||
                                            (stage4_col_d1 == 0)) ?
                                           {LR_WIDTH{1'b0}} : lr1_rd_vec[i];
                        end
                    end
                    4'b0100: begin // Lr2 : 垂直向上 (r-1,c)
                        for(i = 0; i < MAX_MATCH_DEPTH; i = i + 1) begin
                            path_prev[i] = (stage4_row_d1 == 0) ?
                                           {LR_WIDTH{1'b0}} : lr2_rd_vec[i];
                        end
                    end
                    4'b1000: begin // Lr3 : 右上对角 (r-1,c+1)
                        for(i = 0; i < MAX_MATCH_DEPTH; i = i + 1) begin
                            path_prev[i] = ((stage4_row_d1 == 0) ||
                                            (stage4_col_d1 == IMG_WIDTH - 1)) ?
                                           {LR_WIDTH{1'b0}} : lr3_rd_vec[i];
                        end
                    end
                    default: begin
                        // path_prev 保持全 0，最小值树输出 0；该时隙的结果不会被使用。
                    end
                endcase
            end

            genvar d_i;
            for(d_i = 0; d_i < MAX_MATCH_DEPTH ; d_i = d_i + 1) begin : lr_aggregation_compute
                // stage 5 : R 计算
                reg [LR_WIDTH-1:0] R_comb[3:0];
                reg [LR_WIDTH-1:0] R_regi[3:0];

                always @(*) begin : R_i_comb_logic
                    R_comb[0] = path_prev[d_i] - path_prev_min;
                    if(d_i == 0) begin
                        R_comb[1] = SGM_INVALID_COST;
                    end
                    else begin
                        R_comb[1] = path_prev[d_i-1] - path_prev_min + SGM_P1;
                    end
                    if(d_i == MAX_MATCH_DEPTH-1) begin
                        R_comb[2] = SGM_INVALID_COST;
                    end
                    else begin
                        R_comb[2] = path_prev[d_i+1] - path_prev_min + SGM_P1;
                    end
                    R_comb[3] = SGM_P2;
                end

                reg [COST_WIDTH-1:0] hamming_dist_dly;

                always @(posedge sgm_clk) begin
                    if(!rst_n) begin
                        R_regi[0] <= SGM_INVALID_COST;
                        R_regi[1] <= SGM_INVALID_COST;
                        R_regi[2] <= SGM_INVALID_COST;
                        R_regi[3] <= SGM_INVALID_COST;
                        hamming_dist_dly <= SGM_INVALID_COST;
                    end
                    else begin
                        R_regi[0] <= R_comb[0];
                        R_regi[1] <= R_comb[1];
                        R_regi[2] <= R_comb[2];
                        R_regi[3] <= R_comb[3];
                        if(lr_en_delay_chain[0][5]) begin
                            hamming_dist_dly <= hamming_dist[d_i];
                        end
                    end
                end

                // stage 6 : Lr_curr 计算
                // 4 选 1 最小值也改成两级两两比较（tie 取较小 index）。
                wire [LR_WIDTH-1:0] R_min_01 = (R_regi[0] <= R_regi[1]) ? R_regi[0] : R_regi[1];
                wire [LR_WIDTH-1:0] R_min_23 = (R_regi[2] <= R_regi[3]) ? R_regi[2] : R_regi[3];
                wire [LR_WIDTH-1:0] R_min_comb = (R_min_01 <= R_min_23) ? R_min_01 : R_min_23;

                wire [LR_WIDTH-1:0] Lr_curr_comb;
                reg [LR_WIDTH-1:0] Lr_curr_regi;

                assign Lr_curr_comb = hamming_dist_dly + R_min_comb;

                always @(posedge sgm_clk) begin
                    if(!rst_n) begin
                        Lr_curr_regi <= SGM_INVALID_COST;
                    end
                    else begin
                        if(|lr_en_flag_stg6) begin
                            Lr_curr_regi <= Lr_curr_comb;
                        end
                    end
                end

                assign Lr_curr_stg6[d_i] = Lr_curr_comb;

                // stage 7 : Lr_sum 累加（4 路方向轮转累加）
                always @(posedge sgm_clk) begin
                    if(!rst_n) begin
                        Lr_sum[d_i] <= {SUM_WIDTH{1'b0}};
                    end
                    else begin
                        case(lr_en_flag_stg7)
                        4'b0001:begin
                            Lr_sum[d_i] <= {{(SUM_WIDTH-LR_WIDTH){1'b0}},Lr_curr_regi};
                        end
                        4'b0010:begin
                            Lr_sum[d_i] <= Lr_sum[d_i] + Lr_curr_regi;
                        end
                        4'b0100:begin
                            Lr_sum[d_i] <= Lr_sum[d_i] + Lr_curr_regi;
                        end
                        4'b1000:begin
                            Lr_sum[d_i] <= Lr_sum[d_i] + Lr_curr_regi;
                        end
                        default:begin
                            Lr_sum[d_i] <= Lr_sum[d_i];
                        end
                        endcase
                    end
                end
            end

            // Lr0 寄存器递推更新：stage6 结束后立即写回
            always @(posedge sgm_clk) begin
                if(!rst_n) begin
                    for(i = 0; i < MAX_MATCH_DEPTH; i = i + 1) begin
                        Lr0_prev[i] <= {LR_WIDTH{1'b0}};
                    end
                    Lr0_prev_min <= {LR_WIDTH{1'b0}};
                end
                else begin
                    if(lr_en_delay_chain[0][6]) begin
                        for(i = 0; i < MAX_MATCH_DEPTH; i = i + 1) begin
                            Lr0_prev[i] <= Lr_curr_stg6[i];
                        end
                        Lr0_prev_min <= lr0_curr_min_comb;
                    end
                end
            end
        end

        begin: WTA_tree // WTA 比较树：两两比较树选择最小聚合代价对应的视差
            localparam WTA_TREE_LEVELS = MAX_MATCH_DEPTH_WIDTH;
            wire [SUM_WIDTH-1:0] wta_cost_node [WTA_TREE_LEVELS:0][MAX_MATCH_DEPTH-1:0];
            wire [DISPARITY_WIDTH-1:0] wta_disp_node [WTA_TREE_LEVELS:0][MAX_MATCH_DEPTH-1:0];
            wire [SUM_WIDTH-1:0] wta_min_cost;
            wire [DISPARITY_WIDTH-1:0] wta_disp_comb;

            genvar wt_l, wt_n;
            for(wt_n = 0; wt_n < MAX_MATCH_DEPTH; wt_n = wt_n + 1) begin: wta_leaf
                assign wta_cost_node[0][wt_n] = Lr_sum[wt_n];
                assign wta_disp_node[0][wt_n] = wt_n[DISPARITY_WIDTH-1:0];
            end
            for(wt_l = 0; wt_l < WTA_TREE_LEVELS; wt_l = wt_l + 1) begin: wta_lv
                for(wt_n = 0; wt_n < (MAX_MATCH_DEPTH >> (wt_l + 1)); wt_n = wt_n + 1) begin: wta_nd
                    assign wta_cost_node[wt_l+1][wt_n] =
                        (wta_cost_node[wt_l][2*wt_n] <= wta_cost_node[wt_l][2*wt_n+1]) ?
                         wta_cost_node[wt_l][2*wt_n] : wta_cost_node[wt_l][2*wt_n+1];
                    assign wta_disp_node[wt_l+1][wt_n] =
                        (wta_cost_node[wt_l][2*wt_n] <= wta_cost_node[wt_l][2*wt_n+1]) ?
                         wta_disp_node[wt_l][2*wt_n] : wta_disp_node[wt_l][2*wt_n+1];
                end
            end
            assign wta_min_cost = wta_cost_node[WTA_TREE_LEVELS][0];
            assign wta_disp_comb = wta_disp_node[WTA_TREE_LEVELS][0];

            // 输出像素坐标计数器：每个 WTA 数据眼推进一次，
            // 帧末不再依赖 stage4 坐标链，保证最后一行的 hsync 也能产生。
            reg [COL_CNT_WIDTH-1:0] wta_col_cnt;
            reg [ROW_CNT_WIDTH-1:0] wta_row_cnt;

            always @(posedge sgm_clk) begin
                if(!rst_n) begin
                    wta_col_cnt <= {COL_CNT_WIDTH{1'b0}};
                    wta_row_cnt <= {ROW_CNT_WIDTH{1'b0}};
                end
                else begin
                    if(vsync_delay_chain[3] && !vsync_delay_chain[4]) begin
                        wta_col_cnt <= {COL_CNT_WIDTH{1'b0}};
                        wta_row_cnt <= {ROW_CNT_WIDTH{1'b0}};
                    end
                    else if(lr_en_delay_chain[0][11]) begin
                        wta_col_cnt <= wta_col_cnt == IMG_WIDTH - 1 ?
                                       {COL_CNT_WIDTH{1'b0}} : wta_col_cnt + 1'b1;
                        if(wta_col_cnt == IMG_WIDTH - 1) begin
                            wta_row_cnt <= wta_row_cnt + 1'b1;
                        end
                    end
                end
            end

            // WTA 选择逻辑已由上面的两两比较树实现，不再使用串行
            // 优先级链（原 for(i...) if(Lr_sum[i] < wta_min_cost) 链）。

            always @(posedge sgm_clk) begin
                if(!rst_n) begin
                    disparity <= {DISPARITY_WIDTH{1'b0}};
                    disparity_href  <= 1'b0;
                    disparity_hsync <= 1'b0;
                    disparity_vsync <= 1'b0;
                end
                else begin
                    if(lr_en_delay_chain[0][11]) begin
                        disparity       <= wta_disp_comb;
                        disparity_href  <= 1'b1;
                        disparity_hsync <= (wta_col_cnt == IMG_WIDTH - 1);
                        disparity_vsync <= (wta_row_cnt == 0) && (wta_col_cnt == 0);
                    end
                    else begin
                        disparity_href  <= 1'b0;
                        disparity_hsync <= 1'b0;
                        disparity_vsync <= 1'b0;
                    end
                end
            end
        end
    endgenerate

    // ===================== 行缓冲 RAM 实例化（自编双端口 RAM） =====================
    // Lr1/Lr2/Lr3 三个方向按 stage4/stage6 时隙分时复用同一块 sdp_ram。
    sdp_ram #(
        .ADDR_WIDTH (SHARED_RAM_AW ),
        .DATA_WIDTH (PATH_RAM_DW   ),
        .MEM_DEPTH  (SHARED_RAM_DEPTH)
    ) u_lr_shared_ram (
        .clk        (sgm_clk           ),
        .rst_n      (rst_n             ),
        .wr_addr    (shared_ram_wr_addr),
        .wr_data    (shared_ram_wr_data),
        .wr_en      (shared_ram_wr_en  ),
        .rd_addr    (shared_ram_rd_addr),
        .rd_en      (shared_ram_rd_en  ),
        .rd_data    (shared_ram_rd_data)
    );

endmodule
