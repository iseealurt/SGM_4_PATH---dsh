//============================================================================
// sgm_new_3 : compatibility wrapper of the completed 4-path SGM PE.
// The full architecture lives in sgm_new_4 (census -> hamming -> 4-path
// aggregation with self-written dual-port RAM -> WTA).
// SystemVerilog migration of sgm_new_3.v: module/port/parameter names and
// wrapper behaviour unchanged.
//============================================================================
module sgm_new_3 #(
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
    input   logic                           sgm_clk                 ,
    input   logic                           rst_n                   ,

    input   logic                           cmr_vsync_fifo_empty    ,
    input   logic                           cmr1_line_fifo_empty    ,
    input   logic   [CENSUS_WIDTH-1:0]      cmr1_census             ,

    input   logic                           cmr2_line_fifo_empty    ,
    input   logic   [CENSUS_WIDTH-1:0]      cmr2_census             ,

    output  logic                           cmr_vsync_fifo_rd_en    ,
    output  logic                           cmr_census_fifo_rd_en   ,

    output  logic                           disparity_vsync         ,
    output  logic                           disparity_hsync         ,
    output  logic                           disparity_href          ,
    output  logic   [DISPARITY_WIDTH-1:0]   disparity
);
    localparam MAX_MATCH_DEPTH_WIDTH = $clog2(MAX_MATCH_DEPTH);

    logic                       core_vsync_rd_en;
    logic                       core_census_rd_en;
    logic                       core_disparity_vsync;
    logic                       core_disparity_hsync;
    logic                       core_disparity_href;
    logic [DISPARITY_WIDTH-1:0] core_disparity;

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

    always_comb begin
        cmr_vsync_fifo_rd_en = core_vsync_rd_en;
        cmr_census_fifo_rd_en = core_census_rd_en;
        disparity_vsync  = core_disparity_vsync;
        disparity_hsync  = core_disparity_hsync;
        disparity_href   = core_disparity_href;
        disparity        = core_disparity;
    end
endmodule
