# Camera-path unit simulations (`hw/soc/sim/cam_tb`)

WSL Ubuntu ships `iverilog` (Icarus Verilog, SystemVerilog via `-g2012`); ModelSim
`vsim` on this machine fails with "Failure to obtain a Verilog simulation license".
The tests below are plain-text SystemVerilog testbenches, compiled and run in WSL:

```powershell
# from a Windows shell (WSL Ubuntu must be installed):
$tmp = "$env:TEMP\run_all_cam.sh"
Copy-Item Pango_version_project\sgm_4_path_dsh\hw\soc\sim\cam_tb\run_all.sh $tmp -Force
$wslp = "/mnt/" + $tmp.Substring(0,1).ToLower() + $tmp.Substring(2).Replace('\','/')
wsl.exe -d Ubuntu -- bash $wslp
```

`run_all.sh` copies the RTL + testbench files into `~/sgm_sim/<test>/` (the
workspace path contains spaces and lives on `/mnt/e`, so builds run in the WSL
home directory) and runs:

| testbench | DUT(s) | what is checked | result |
|---|---|---|---|
| `tb_sccb.sv` | `soc_sccb_wr` | 4-byte SCCB write (0x78, addr hi, addr lo, data); ACK; NACK when slave does not ack; busy/done | PASS |
| `tb_ov5640_init.sv` | `soc_ov5640_init` + table + `soc_sccb_wr` | shortened delays (CLK_HZ=1 MHz): 254 write starts, last entry 0x3821/0x00, done=1, error=0, cam_rst_n=1, table[0]/[1]/[253] values | PASS |
| `tb_dvp_capture.sv` | `soc_dvp_capture` + `soc_async_fifo` | 1 warm-up frame skipped; 2x32-pixel frame gives SOF(seq=1), 4 x 256-bit beats, EOF(pix=64, lines=2, beats=4); pixel packing order (pixel 0 in [15:0], two bytes -> RGB565) | PASS |
| `tb_cam_dma.sv` | `soc_cam_dma` + behavioural FIFO/AXI write slave | good frame: 2400 x AWLEN=7 bursts, 19200 W beats, slot=seq[1:0], last address 0x00595F00; wrong pixel count / overflow flag -> ev_bad; alloc denied -> drop whole frame, ev_starve, no bursts; recovery after drop; EOF in mid-burst -> zero pad + ev_bad, next SOF restarts | PASS |
| `tb_frame_mgr.sv` | `soc_frame_mgr` | pair start (slots/seqs/pseudo slot), candidate replace -> drop_busy, candidate launched when compute free, rej_window on dt>=threshold, drop_superseded, display acquire holds (incl. pseudo slot), latest READY slot not allocatable, ev_starve pass-through | PASS |

| `tb_rect_engine.sv` | `soc_rect_engine` + behavioural AXI4 256-bit memory | 3 LUT passes on mirrored two-tone RGB565 pictures: identity (gray=source, valid x<=638,y<=478), dx=+8 (shift, valid x<=637), dx=+4 (0.5 px bilinear, boundary 96 / 128 / 64, valid x<=638); CORR gray packing 32 px/word and mask bitmap | PASS |

| `tb_pseudo_writer.sv` | `soc_pseudo_writer` + behavioural AXI4 memory + 64-bit result stream | 307200-word result stream (d=(x+y)%32, vfilled pattern), even/odd-row L/R mask bitmaps; checks 2400 bursts / 19200 W beats / 2880 mask reads and every one of the 307200 PSEUDO pixels (validity, JET32[d], black) | PASS |

| `tb_display.sv` + `stub_serdes.v` | `soc_display_out` + `soc_display_fetch` + `soc_display_linebuf` + `soc_hdmi_timing` (+ reference `rgb2tmds/tmds_encoder/outputserdes`, primitives stubbed) | 480-row row-dependent RAW L/R pattern via a behavioural AXI4 read memory; monitors internal `pix565` from ypos 32 to 570: 307200 pixels per raw region correct, pseudo region (en_p=0) and all non-region pixels black; fetch/linebuf/out timing + ready-toggle handshake | PASS (~32 s, 1.34M pixel clocks) |

| `tb_lut_loader.sv` | `soc_lut_loader` + `soc_lut_preload_src` + behavioural AXI4 write memory | header (SGLT/v1/640x480/Q4.3/CRC32) + two identity-LUT streams; checks done/lut_valid/flags, 2400 AWLEN=15 bursts (512 B), 38400 W beats, sequential addresses, written data | PASS (~11 s) |

The last recorded console output is `results_iverilog.txt`.

Six real RTL bugs were found by these tests and fixed (see
`MIGRATION_PG2L200H.md` sections 2.16 and 7.8):

1. `soc_cam_dma` D_NEXT state discarded pixel beats after the first burst
   (rpop was asserted in D_NEXT); now it only latches a non-data marker and
   otherwise issues the next burst. Without the fix only 1 of 2400 bursts was
   written and no frame could ever be committed.
2. `soc_frame_mgr.pair_pseudo_slot` was the combinational `pfree`; it changed
   immediately after the pseudo slot was reserved, so the sequencer sampled the
   wrong pseudo slot. It is now a register (`pair_pseudo_slot_r`) loaded on
   `start_pair`.
3. `soc_rect_engine` output `sum_c[15:8]` (>>8) instead of `(sum+32)>>6`
   (SOC_SPEC 8.3; weight sum is 64) - gray values were 1/4 of the correct ones.
   Fixed to `sum_c[13:6]`; the rect engine test checks identity, +1 px shift and
   0.5 px bilinear (boundary pixel 96) on both eyes.
4. `soc_pseudo_writer.mr_win` was 640 bits; `rshift_c << 31` truncated the top 31
   right-mask bits (x-d in 609..639) -> those pixels read mask 0 and went black.
   Now 671 bits with `{rshift_c, 31'd0}` and a matching shift; the pseudo writer
   test compares all 307200 output pixels (5238 wrong before the fix, 0 after).
5. `soc_display_out` read the wrong line-buffer bank: `lbank = line_y[0]` and
   `bank_q <= ypos[0]` select bank ~(vcnt&1) while the fetch writes target line W
   into bank W&1 -> every display line showed the neighbouring source row. Fixed
   to `~line_y[0]` / `~ypos[0]`; the display test now passes 307200 pixels per
   raw region (a row-dependent pattern is required to see this).
6. `soc_lut_loader` header CRC compare needed the final XOR: `h_hcrc == ~hdr_crc_calc`
   (the reflected CRC with init 0xFFFFFFFF is inverted at the end); without it every
   header was rejected (`lut_err_hdr`). Found by `tb_lut_loader`.
