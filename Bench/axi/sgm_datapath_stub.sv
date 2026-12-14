/* verilator lint_off DECLFILENAME */
// ============================================================================
// sgm_datapath_stub.sv  (TEST ONLY - never part of RTL/)
//
// Behavioural stub of sgm_datapath for protocol-level BFM tests of sgm_top
// before/without the real datapath. It implements the frozen port contract of
// docs/INTERFACES.md section 2 with a simple streaming transform:
//
//   pix = in_data : left = pix[7:0], right = pix[15:8]
//   disp_int      = {8'h00, left}
//   disp_sub      = {left, right}
//   confidence    = right ^ conf_thresh
//   valid_raw     = (confidence >= conf_thresh)
//   valid_filled  = valid_raw & backend_cfg[1]
//   disp_final    = disp_sub ^ {backend_cfg[3:0], fill_max_dist[11:0]}
//   out_data      = {disp_final, 6'b0, valid_filled, valid_raw,
//                    confidence, disp_sub, disp_int}
//
// conf_thresh/backend_cfg/fill_max_dist are sampled at start.
// ============================================================================
module sgm_datapath #(
  parameter int IMG_WIDTH             = 640,
  parameter int IMG_HEIGHT            = 480,
  parameter int MAX_MATCH_DEPTH_WIDTH = 5,
  parameter int SGM_P1                = 3,
  parameter int SGM_P2                = 24,
  parameter int SGM_INVALID_COST      = 48,
  parameter int SUB_FRAC_BITS         = 4
) (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        start,
  input  logic        abort,
  input  logic [7:0]  conf_thresh,
  input  logic [3:0]  backend_cfg,
  input  logic [11:0] fill_max_dist,
  output logic        busy,
  input  logic        in_valid,
  output logic        in_ready,
  input  logic [15:0] in_data,
  output logic        out_valid,
  input  logic        out_ready,
  output logic [63:0] out_data,
  output logic        done,
  output logic [7:0]  err_flags
);
  localparam int TOTAL = IMG_WIDTH * IMG_HEIGHT;
  localparam logic [19:0] TOTAL_20 = 20'(TOTAL);
  localparam int FD = 8;

  logic [63:0] fifo [0:FD-1];
  logic [2:0]  wr_ptr, rd_ptr;
  logic [3:0]  fcnt;
  logic [19:0] in_cnt, out_cnt;
  logic [7:0]  conf_q;
  logic [3:0]  cfg_q;
  logic [11:0] fmd_q;
  logic        busy_q, done_q;

  // parameters are accepted but not needed by this behavioural stub
  /* verilator lint_off UNUSEDSIGNAL */
  logic unused_params;
  assign unused_params = &{1'b0, MAX_MATCH_DEPTH_WIDTH[0], SGM_P1[0], SGM_P2[0],
                           SGM_INVALID_COST[0], SUB_FRAC_BITS[0]};
  /* verilator lint_on UNUSEDSIGNAL */

  function automatic logic [63:0] pack_word(
    input logic [15:0] p,
    input logic [7:0]  th,
    input logic [3:0]  cfg,
    input logic [11:0] fmd
  );
    logic [7:0]  l, r, c;
    logic        vr, vf;
    logic [15:0] di, ds, df;
    begin
      l  = p[7:0];
      r  = p[15:8];
      di = {8'h00, l};
      ds = {l, r};
      c  = r ^ th;
      vr = (c >= th);
      vf = vr & cfg[1];
      df = ds ^ {cfg, fmd};
      pack_word = {df, 6'b000000, vf, vr, c, ds, di};
    end
  endfunction

  logic in_fire, out_fire;
  assign busy     = busy_q;
  assign done     = done_q;
  assign in_ready = busy_q && (in_cnt < TOTAL_20) && (fcnt < 4'd8);
  assign out_valid = busy_q && (fcnt != 4'd0);
  assign out_data = fifo[rd_ptr];
  assign in_fire  = in_valid && in_ready;
  assign out_fire = out_valid && out_ready;
  assign err_flags = 8'h00;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      busy_q  <= 1'b0;
      done_q  <= 1'b0;
      in_cnt  <= 20'd0;
      out_cnt <= 20'd0;
      wr_ptr  <= 3'd0;
      rd_ptr  <= 3'd0;
      fcnt    <= 4'd0;
      conf_q  <= 8'h00;
      cfg_q   <= 4'h0;
      fmd_q   <= 12'h000;
    end else begin
      done_q <= 1'b0;
      if (abort) begin
        busy_q  <= 1'b0;
        in_cnt  <= 20'd0;
        out_cnt <= 20'd0;
        wr_ptr  <= 3'd0;
        rd_ptr  <= 3'd0;
        fcnt    <= 4'd0;
      end else if (start && !busy_q) begin
        busy_q  <= 1'b1;
        in_cnt  <= 20'd0;
        out_cnt <= 20'd0;
        wr_ptr  <= 3'd0;
        rd_ptr  <= 3'd0;
        fcnt    <= 4'd0;
        conf_q  <= conf_thresh;
        cfg_q   <= backend_cfg;
        fmd_q   <= fill_max_dist;
      end else if (busy_q) begin
        case ({in_fire, out_fire})
          2'b10: begin
            fifo[wr_ptr] <= pack_word(in_data, conf_q, cfg_q, fmd_q);
            wr_ptr <= wr_ptr + 3'd1;
            fcnt   <= fcnt + 4'd1;
            in_cnt <= in_cnt + 20'd1;
          end
          2'b01: begin
            rd_ptr  <= rd_ptr + 3'd1;
            fcnt    <= fcnt - 4'd1;
            out_cnt <= out_cnt + 20'd1;
            if ((out_cnt + 20'd1) >= TOTAL_20) begin
              busy_q <= 1'b0;
              done_q <= 1'b1;
            end
          end
          2'b11: begin
            fifo[wr_ptr] <= pack_word(in_data, conf_q, cfg_q, fmd_q);
            wr_ptr  <= wr_ptr + 3'd1;
            rd_ptr  <= rd_ptr + 3'd1;
            in_cnt  <= in_cnt + 20'd1;
            out_cnt <= out_cnt + 20'd1;
            if ((out_cnt + 20'd1) >= TOTAL_20) begin
              busy_q <= 1'b0;
              done_q <= 1'b1;
            end
          end
          default: ;
        endcase
      end
    end
  end
endmodule
/* verilator lint_on DECLFILENAME */
