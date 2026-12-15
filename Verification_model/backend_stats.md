# Golden-vector self-check / backend statistics

- MATLAB: 9.14.0.2206163 (R2023a)
- Generated: 2026-12-15 09:29:12
- Reproduce with: `cd Verification_model; small_flow; sgm_img_flow(640,480,32); verify_vectors`
- Config: CONF_THRESH=8, BACKEND_CFG=4'b0011 (SUBPIX=1, HOLE_FILL=1, MEDIAN=0, FILL_MODE=0), FILL_MAX_DIST=0, SUB_FRAC_BITS=4, FILL_PASSES=2
- Hole fill (SPEC v0.3 2.5): 2 global synchronous 3x3 rounds (weights orthogonal=2, diagonal=1) + row-wise residual fallback

## Statistics (computed from the hex files)

```
dataset=small
size=32x12 pixels=384 disparity_levels=32
config=CONF_THRESH=8 BACKEND_CFG=4'b0011 (SUBPIX=1 HOLE_FILL=1 MEDIAN=0 FILL_MODE=0) FILL_MAX_DIST=0 SUB_FRAC_BITS=4 FILL_PASSES=2
disp_int: min=0 max=16 mean=2.9661 nonzero=220
disp_int_hist: d0=164 d1=53 d2=47 d3=14 d4=18 d5=13 d6=3 d7=9 d8=6 d9=4 d10=9 d11=9 d12=11 d13=11 d14=12 d15=0 d16=1 d17=0 d18=0 d19=0 d20=0 d21=0 d22=0 d23=0 d24=0 d25=0 d26=0 d27=0 d28=0 d29=0 d30=0 d31=0
confidence: min=0 max=198 mean=12.7682
low_confidence (<8): count=255 ratio=66.4062%
valid_raw: count=129 ratio=33.5938%
valid_filled: count=384 ratio=100.0000%
filled_pixels (raw invalid -> filled valid): count=255 ratio=66.4062%
unfilled_invalid (valid_filled=0): count=0 ratio=0.0000%
disp_sub (Q12.4): min=0 max=254 mean_int=47.3125 mean_px=2.9570
disp_final (Q12.4): min=0 max=254 mean_int=63.6172 mean_px=3.9761
filled_pixels disp_final mean_px=4.3385

dataset=img
size=640x480 pixels=307200 disparity_levels=32
config=CONF_THRESH=8 BACKEND_CFG=4'b0011 (SUBPIX=1 HOLE_FILL=1 MEDIAN=0 FILL_MODE=0) FILL_MAX_DIST=0 SUB_FRAC_BITS=4 FILL_PASSES=2
disp_int: min=0 max=31 mean=18.4785 nonzero=302351
disp_int_hist: d0=4849 d1=2551 d2=2581 d3=2488 d4=2426 d5=2413 d6=2773 d7=6120 d8=11211 d9=12748 d10=20632 d11=29532 d12=18834 d13=9213 d14=5342 d15=4848 d16=3658 d17=3779 d18=5249 d19=6116 d20=7357 d21=8625 d22=8795 d23=8545 d24=9008 d25=9516 d26=9908 d27=12227 d28=14021 d29=16150 d30=19452 d31=26233
confidence: min=0 max=198 mean=11.0572
low_confidence (<8): count=151933 ratio=49.4574%
valid_raw: count=155267 ratio=50.5426%
valid_filled: count=307200 ratio=100.0000%
filled_pixels (raw invalid -> filled valid): count=151933 ratio=49.4574%
unfilled_invalid (valid_filled=0): count=0 ratio=0.0000%
disp_sub (Q12.4): min=0 max=496 mean_int=296.0625 mean_px=18.5039
disp_final (Q12.4): min=0 max=496 mean_int=299.1398 mean_px=18.6962
filled_pixels disp_final mean_px=19.2656

```

## Independent self-check results (all expected 0)

| Check | small (32x12) | img (640x480) |
|---|---|---|
| hex format: line count = W*H, exact width, LF | PASS | PASS |
| packed out: unpacked fields vs stage files (6 fields) | 0 | 0 |
| packed out: reserved bits [47:42] nonzero | 0 | 0 |
| packed out: independent repack == out file | 0 | 0 |
| stage 1 disp_int vs independent recompute | 0 | 0 |
| stage 2 confidence vs independent recompute | 0 | 0 |
| stage 3 disp_sub (Q12.4) vs independent recompute | 0 | 0 |
| stage 4 disp_final (Q12.4) vs independent recompute | 0 | 0 |
| valid_raw vs independent recompute | 0 | 0 |
| valid_filled vs independent recompute | 0 | 0 |

Small configuration independent full pipeline (from `small_pix.hex`):

- census Lc/Rc mismatch vs `small_reference.mat`: 0 / 0
- matching cost mismatch: 0
- Ssum mismatch: 0
- WTA disp_int mismatch: 0

Real image:

- `img_pix.hex` bytes vs source PNG pair mismatches: 0
- census boundary-zero check (1=pass): 1; 1000-pixel scalar spot-check mismatches: 0
- `img_exp_disp_int.hex` vs legacy `img_exp_disp.hex` mismatches: 0
- `img_exp_disp_int.hex` vs `img_reference.mat` dispMat mismatches: 0
- integer SGM stage is the unchanged legacy 4-path reference (already bit-exact vs RTL);
  backend stages above are independently re-derived from the saved Ssum and all match.

Backend variant checks on the small configuration (`sgm_backend_ref` vs independent model):

| BACKEND_CFG / option | mismatches |
|---|---|
| 0000 no backend | 0 |
| 0001 subpix only | 0 |
| 0010 fill only (nearest) | 0 |
| 1011 linear residual fill | 0 |
| 0011 fill_max_dist=2 | 0 |
| 0111 median (nearest) | 0 |
| 1111 linear residual + median | 0 |
| 1011 linear residual + fill_max_dist=2 | 0 |
| 0011 fill_max_dist=1 (unfilled branch) | 0 |

**RESULT: PASS** - all self-checks are 0 mismatches.
