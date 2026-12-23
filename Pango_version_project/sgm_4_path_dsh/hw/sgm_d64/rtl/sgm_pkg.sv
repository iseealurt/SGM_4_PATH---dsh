//============================================================================
// sgm_pkg.sv
// Shared constants for the SGM 4-path data path / AXI wrapper.
// Names and bit positions follow docs/INTERFACES.md section 1 (frozen).
//============================================================================
package sgm_pkg;
    localparam int SGM_VERSION        = 32'h01;
    localparam int CENSUS_WIDTH       = 24;
    localparam int DISP_WIDTH         = 16;
    localparam int CONF_WIDTH         = 8;
    localparam int SUB_FRAC_BITS      = 4;
    localparam int SUB_DISP_WIDTH     = 16;

    // BACKEND_CFG bit positions (CSR 0x0C)
    localparam int CFG_SUBPIXEL_EN    = 0;
    localparam int CFG_HOLE_FILL_EN   = 1;
    localparam int CFG_MEDIAN_EN      = 2;
    localparam int CFG_FILL_MODE      = 3;  // 0 nearest, 1 linear

    // CTRL bit positions (CSR 0x00)
    localparam int CTRL_START         = 0;
    localparam int CTRL_SOFT_RESET    = 1;
    localparam int CTRL_ABORT         = 2;

    // STATUS bit positions (CSR 0x04)
    localparam int ST_BUSY            = 0;
    localparam int ST_DONE            = 1;
    localparam int ST_ERR_PROTOCOL    = 2;
    localparam int ST_ERR_OVERFLOW    = 3;
    localparam int ST_ERR_UNDERFLOW   = 4;
    localparam int ST_ERR_FRAME_ABORT = 5;

    // CSR byte offsets
    localparam int CSR_CTRL           = 32'h00;
    localparam int CSR_STATUS         = 32'h04;
    localparam int CSR_CONF_THRESH    = 32'h08;
    localparam int CSR_BACKEND_CFG    = 32'h0C;
    localparam int CSR_FILL_MAX_DIST  = 32'h10;
    localparam int CSR_FRAME_COUNT    = 32'h14;
    localparam int CSR_CAP0           = 32'h18;
    localparam int CSR_CAP1           = 32'h1C;
    localparam int CSR_CAP2           = 32'h20;
    localparam int CSR_ERR_INFO       = 32'h24;

    // Default configuration (SPEC 2.8)
    localparam int CONF_THRESH_DEFAULT = 8;
    localparam int BACKEND_CFG_DEFAULT = 32'h3;
endpackage
