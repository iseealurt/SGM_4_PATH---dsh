# D64 numeric golden for the real camera pair (identity-LUT rectified gray)

Generated offline by `hw/soc/tools/real_pair_golden.py` + the existing validated pure-Python
reference model `Bench/datapath/ref_model.py` (D=64, 640x480, conf=8, cfg=3, fmd=0).

Input: identity-LUT rectified gray pair from `../real_left_640x480.png` / `../real_right_640x480.png`
(`real_pair_left_gray_rect.bin`, `real_pair_right_gray_rect.bin`; packed into `real_pair_pix.hex`
as low byte = left gray, high byte = right gray, one 16-bit word per line, 307200 lines).

- `real_pair_d64_exp_out.hex` — 64-bit result word per pixel, little-endian hex (307200 lines);
  SHA-256 `64a8d17c6627d1e7331559e3a2512f08529566b289485c3ebcb06e34e613628f`.
  Fields: `{disp_final[15:0]@63:48, 6'b0@47:42, valid_filled@41, valid_raw@40, confidence[7:0]@39:32, disp_sub[15:0]@31:16, disp_int[15:0]@15:0}`.
- `real_pair_d64_valid_filled.hex` — per-pixel `valid_filled` byte stream (all 1 for this model run).
- Reference stats: `valid_raw=93869` (30.56%), `valid_filled=307200`, `disp_int` mean 32.04,
  `disp_final` range 0..1008 mean 32.93 px, confidence mean 6.44 max 78.
- Expected PSEUDO after `soc_pseudo_writer` JET32 clamp: RGB565 LE CRC32 `7844cafb`,
  RGB888 zero-extended CRC32 `5fa56c2a`, valid 301626 / black 5574.

Caveats:
- This golden is from the existing pure-Python reference model (`ref_model.py`), validated against
  the archived `Verification_model/img_d64_exp_out.hex` for the Adirondack pair (SHA-256 identical,
  0 diffs). It has **not yet been numerically verified against the frozen RTL SGM core** on this
  real pair; that is the purpose of the M3 `full_rtl` check.
- The real pair is unrectified in this baseline (rect step used identity LUT; about 2 px global
  vertical mismatch). It is a direct camera pair input (not a screen photo); its noisy SGM output
  is only used for RTL vs MATLAB bit-exact functional equivalence, not visual quality. MATLAB
  `rectifyStereoImages(stereoParams)` confirms that proper epipolar rectification removes the
  vertical mismatch and improves the disparity structure (see acceptance report figure 15).
- Regenerate: `python hw/soc/tools/real_pair_golden.py --emit-sgm-inputs <dir>` then run
  `Bench/datapath/ref_model.py --pix <dir>/real_pair_pix.hex --w 640 --h 480 --d 64 --conf 8 --cfg 3 --fmd 0 --out <dir>`.
