# P1-02 findings (soc_dvp_capture + soc_async_fifo)

Status (v0.13, 2026-12-22): FINDING-DVP-1 was fixed as a **comment-only** RTL change
(`hw/soc/rtl/soc_dvp_capture.sv` lines 13-14 now read `bit1 (data[53]) = FIFO overflow`);
behaviour is unchanged.  The tests assert the actual RTL encoding.  Other notes below are
still current.

## FINDING-DVP-1 (documentation vs RTL) — FIXED (v0.13, comment only): EOF overflow flag is bit1 (0x02), not bit0

* RTL comment (`hw/soc/rtl/soc_dvp_capture.sv` lines 13-14):
  `tag 0x02 : EOF, data[19:0]=pixel count, [35:20]=line count, [51:36]=beat count, [59:52]=error flags (bit0 = FIFO overflow)`
* Actual RTL (line 76):
  `wdata <= {8'h02, 196'd0, 6'd0, ovf, 1'b0, beat_cnt, line_cnt, pix_cnt};`
  Bit layout from LSB: pix_cnt[19:0], line_cnt[35:20], beat_cnt[51:36], `1'b0` at data[52],
  `ovf` at **data[53]**, 6'd0 at [59:54], 196'd0 at [255:60], 8'h02 at [263:256].
  So the error-flags byte `data[59:52]` is `0x02` when overflow happened and `0x00` otherwise
  (bit0 at data[52] is always 0).
* Consistent consumers: `soc_cam_dma` only checks `marker_q[59:52] == 8'd0`, and the old
  golden `hw/soc/sim/cam_tb/tb_cam_dma.sv` pushes overflow as `8'h02` (line 152).
  So the SoC is internally consistent with the RTL; the comment wording ("bit0") is wrong
  (the plan/spec phrase "溢出 err 位" does not define a bit index).
* Evidence: `test_fifo_overflow_flag` PASS checks in `run.log`:
  `CHECK overflow_eof_counts_960_6_60 PASS`, `CHECK overflow_err_flag_is_bit1_data53_as_RTL_codes PASS`
  (asserts flags == 0x02, data[53] == 1, data[52] == 0), `CHECK overflow_eof_counts_960_6_60 PASS`.
* Fix applied (v0.13, A2 with A0 authorization): the RTL comment in `soc_dvp_capture.sv`
  lines 13-14 now reads `bit1 (data[53]) = FIFO overflow`; behaviour is unchanged
  (bit0 at data[52] remains 0; `soc_cam_dma` and `tb_cam_dma.sv` already used 0x02).

## LIMITATION / notes

* `soc_dvp_capture` has no line-length error flag at all: short line, long line, missing
  line and early-vref frames are emitted with `err=0` and the **observed** counts
  (pix/lines/beats).  Rejection of such frames happens only in `soc_cam_dma` by comparing
  EOF counts with 307200/480/19200 (P1-03).  Verified in `test_abnormal_line_lengths`
  and `test_early_vref`.
* Frame geometry: the exception cases (short line 30 px, long line 40 px, missing line,
  early vref after 40 px, zero-pixel frame, FIFO overflow with 60 beats) run on a build with
  `WARMUP_FRAMES=1` and small frames to keep iverilog fast; the FSM, counters and beat
  packer are identical RTL.  The full **640x480** frame (19200 beats, random RGB565)
  is run once on an elaboration with **no parameter override** (RTL default
  `WARMUP_FRAMES=10`; 10 warm-up vref-only frames discarded, frame seq=10 captured,
  trailing SOF seq=11).  Sim time 8,637,603 ns; wall ~80 s.
* Warm-up frames are sent as vref pulses only (no pixel data) because the RTL ignores
  all pixel data while `capturing=0`; this is not a functional shortcut.
* `dvp_fifo_top.sv` in this directory is a simulation-only harness instantiating the
  unmodified `soc_dvp_capture` + `soc_async_fifo` (WIDTH=264, ADDR_BITS=5 = 32 entries,
  same as `soc_top.sv`).  It is not RTL and is not used by any synthesis filelist.
* Local golden: `dvp_model.py` is self-contained (the shared `cocotb/lib` was not yet
  present when this test was written; it was not switched over afterwards to avoid
  re-validating passing tests late).
