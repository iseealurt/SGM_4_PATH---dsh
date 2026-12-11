//============================================================================
// sgm_new_5 : compatibility wrapper of the completed 4-path SGM PE.
// The full architecture lives in sgm_new_4 (census -> hamming -> 4-path
// aggregation with self-written dual-port RAM -> WTA).
//============================================================================
module sgm_new_5#(
    parameter   CONFIDENCE_THRE      =   1       ,
    parameter   SGM_P1               =   3       ,
    parameter   SGM_P2               =   24      ,
    parameter   IMG_WIDTH            =   640     ,
    parameter   IMG_HEIGHT           =   480     ,
    parameter   MAX_MATCH_DEPTH_WIDTH =  5
)(
    input   wire                            sgm_clk                 ,
    input   wire                            rst_n                   ,

    input   wire                            cmr_vsync_fifo_empty    ,
    input   wire                            cmr1_line_fifo_empty    ,
    input   wire    [23:0]                  cmr1_census             ,

    input   wire                            cmr2_line_fifo_empty    ,
    input   wire    [23:0]                  cmr2_census             ,

    output  wire                            cmr_vsync_fifo_rd_en    ,
    output  wire                            cmr_census_fifo_rd_en   ,

    output  wire                            disparity_vsync         ,
    output  wire                            disparity_hsync         ,
    output  wire                            disparity_href          ,
    output  wire    [15:0]                  disparity
);
    sgm_new_4 #(
        .CONFIDENCE_THRE       (CONFIDENCE_THRE       ),
        .SGM_P1                (SGM_P1                ),
        .SGM_P2                (SGM_P2                ),
        .IMG_WIDTH             (IMG_WIDTH             ),
        .IMG_HEIGHT            (IMG_HEIGHT            ),
        .MAX_MATCH_DEPTH_WIDTH (MAX_MATCH_DEPTH_WIDTH )
    ) u_sgm_core (
        .sgm_clk                (sgm_clk                ),
        .rst_n                  (rst_n                  ),
        .cmr_vsync_fifo_empty   (cmr_vsync_fifo_empty   ),
        .cmr1_line_fifo_empty   (cmr1_line_fifo_empty   ),
        .cmr1_census            (cmr1_census            ),
        .cmr2_line_fifo_empty   (cmr2_line_fifo_empty   ),
        .cmr2_census            (cmr2_census            ),
        .cmr_vsync_fifo_rd_en   (cmr_vsync_fifo_rd_en   ),
        .cmr_census_fifo_rd_en  (cmr_census_fifo_rd_en  ),
        .disparity_vsync        (disparity_vsync        ),
        .disparity_hsync        (disparity_hsync        ),
        .disparity_href         (disparity_href         ),
        .disparity              (disparity              )
    );
endmodule
