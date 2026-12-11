//============================================================================
// sgm_new_3 : compatibility wrapper of the completed 4-path SGM PE.
// The full architecture lives in sgm_new_4 (census -> hamming -> 4-path
// aggregation with self-written dual-port RAM -> WTA).
//============================================================================
module sgm_new_3#(
    parameter   IMG_WIDTH           =   640     ,
    parameter   IMG_HEIGHT          =   480     ,
    parameter   MAX_MATCH_DEPTH     =   32      ,
    parameter   CENSUS_WIDTH        =   24      ,
    parameter   DISPARITY_WIDTH     =   16      ,
    parameter   CONFIDENCE_WIDTH    =   8       ,
    parameter   CONFIDENCE_THRE     =   1       ,
    parameter   SGM_P1              =   3       ,
    parameter   SGM_P2              =   24      ,
    parameter   SGM_LR_WIDTH        =   6       ,
    parameter   SGM_INVALID_COST    =   48
)(
    input   wire                            sgm_clk                 ,
    input   wire                            rst_n                   ,

    input   wire                            cmr_vsync_fifo_empty    ,
    input   wire                            cmr1_line_fifo_empty    ,
    input   wire    [CENSUS_WIDTH-1:0]      cmr1_census             ,

    input   wire                            cmr2_line_fifo_empty    ,
    input   wire    [CENSUS_WIDTH-1:0]      cmr2_census             ,

    output  reg                             cmr_vsync_fifo_rd_en    ,
    output  reg                             cmr_census_fifo_rd_en   ,

    output  reg                             disparity_vsync         ,
    output  reg                             disparity_hsync         ,
    output  reg                             disparity_href          ,
    output  reg    [DISPARITY_WIDTH-1:0]    disparity
);
    localparam MAX_MATCH_DEPTH_WIDTH = $clog2(MAX_MATCH_DEPTH);

    wire                        core_vsync_rd_en;
    wire                        core_census_rd_en;
    wire                        core_disparity_vsync;
    wire                        core_disparity_hsync;
    wire                        core_disparity_href;
    wire [DISPARITY_WIDTH-1:0]  core_disparity;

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
        .cmr_vsync_fifo_rd_en   (core_vsync_rd_en       ),
        .cmr_census_fifo_rd_en  (core_census_rd_en      ),
        .disparity_vsync        (core_disparity_vsync   ),
        .disparity_hsync        (core_disparity_hsync   ),
        .disparity_href         (core_disparity_href    ),
        .disparity              (core_disparity         )
    );

    always @(*) begin
        cmr_vsync_fifo_rd_en = core_vsync_rd_en;
        cmr_census_fifo_rd_en = core_census_rd_en;
        disparity_vsync  = core_disparity_vsync;
        disparity_hsync  = core_disparity_hsync;
        disparity_href   = core_disparity_href;
        disparity        = core_disparity;
    end
endmodule
