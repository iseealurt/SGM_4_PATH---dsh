# p1_uart_cmd — P1-07: UART / command shell / statistics / ms_tick (cocotb + iverilog)

Control-plane verification for SIM_PLAN §5 row **P1-07** (A5u):
`soc_uart_rx`, `soc_uart_tx`, `soc_uart_line_rx` (via the shell), `soc_cmd_shell`,
`soc_stats`, `soc_ms_tick` — **real RTL, unmodified**, cocotb 2.1.0 + Icarus Verilog 12.0
(no Verilator / no SV testbench).

> **P1-FIX-2 (task-9, authorized by A0)**: BUG-01 (`THRESH` 16-bit wrap) was fixed
> in `hw/soc/tools/gen_cmd_shell.py` (P_PARSE emission) and the regenerated
> `hw/soc/rtl/soc_cmd_shell.sv` (only the P_PARSE block differs; see `BUG.md`).
> `test_05_thresh` goldens were switched to the specified behaviour and the full
> suite was re-run PASS; everything else in this directory is unchanged in scope.

## Files

| File | Purpose |
|---|---|
| `run.py` | Position-independent runner. Run from `cocotb/`: `python3 p1_uart_cmd/run.py [--seed N] [--testcase name[,name]]`. Copies RTL + wrapper into `~/sgm_sim/p1/p1_uart_cmd/sim_build/sources`, builds with `get_runner("icarus")`, `build_args=["-g2012"]`, `timescale=("1ns","1ps")`, `always=True`, runs `test_uart_cmd`, parses `results.xml`, writes `run.log`, prints exactly one `TEST_RESULT P1-07 PASS|FAIL seed=<seed> cycles=<ns> wall_s=<x.xx> test=p1_uart_cmd` line, exits 0/1. |
| `tb_uart_cmd_top.sv` | **Test-only wrapper** (not RTL change): wires the real RTL as `soc_top.sv` does. |
| `test_uart_cmd.py` | All cocotb tests (11 `@cocotb.test` = 10 real tests + `test_zz_sim_end` that only reports the end time). Every assertion prints `CHECK <name> PASS|FAIL`. |
| `run.log` | Output of the last real run (cocotb log + all CHECK lines + `TEST_RESULT`). |
| `BUG.md` | BUG-01 (**FIXED** in P1-FIX-2/task-9: `THRESH` numeric >1000 now `ERR RANGE`; generator + regenerated RTL diff, evidence) + RTL-vs-document notes. |

## DUT wiring (`tb_uart_cmd_top.sv`), same as `soc_top.sv`

- `u_cmd_shell`: `soc_cmd_shell #(.CLK_HZ(100_000_000), .BAUD(115_200))` on the 100 MHz
  `clk`. `uart_rxd` / `uart_txd` are the shell pins.
- `u_stats`: `soc_stats` on 100 MHz `clk`; `clrstat = clrstat_pulse`; `.ev_abort(abort_pulse)`
  (as `soc_top.sv` line 1443); all other event inputs / `err_set` driven by the test
  (in `soc_top` they come from the toggle-synchronised `stat_evt_dst` / `err_set_w`,
  which belong to other P1/P3 units, see LIMITATION).
- `status_bits[10:0]`, `err_set[15:0]`, `last_dt_ms[31:0]` driven by the test;
  `last_dt_ms` goes through the same 2-flop `lastdt_c1/c2` synchroniser as in `soc_top`.
- `u_ms_tick`: `soc_ms_tick #(.CLK_HZ(125_000_000))` on the 125 MHz `clk125` (real
  `soc_top` parameters; in `soc_top` its `tick` is unconnected and only `timestamp_ms`
  is used).
- `u_rx` / `u_tx`: standalone `soc_uart_rx` / `soc_uart_tx` #(100 MHz, 115200) for
  frame-format and framing-error tests.
- `u_mon_accel`: a second `soc_cmd_shell #(.CLK_HZ(2_000_000), .BAUD(2_305))` used only
  to observe the `$STAT` monitor period/gating quickly. See "$STAT acceleration".
- `tb_*_cnt`: tiny TB counters of the 1-cycle `start/stop/clrstat/abort` pulses
  (observability only).

Both clocks are generated **inside the HDL wrapper** (`#5` / `#4` with 1ns/1ps
timescale). A Python `cocotb.clock.Clock` made this design ~10x slower in iverilog
(22.8k vs 224k simulated cycles/s measured), so the wrapper uses free-running HDL clocks.

## UART agent

Local pin-level helpers in `test_uart_cmd.py` (task allows either `lib/uart.py` or a
local implementation; local was kept so the file is self-contained and deterministic):

- `uart_send_byte/bytes/str`: start(0), 8 data bits LSB-first, no parity, 1 stop bit,
  ideal bit time `1e9/115200 = 8680.5556 ns` (Timer rounded to whole ps).
- `uart_read_byte`: re-syncs on each `FallingEdge`, samples at mid-bit (1.5, 2.5 … 9.5
  bit times) with the ideal bit time (DUT TX bit = 868 cycles = 8680 ns; worst drift
  at stop centre ≈ 5 ns ≪ half bit 4340 ns). `uart_read_line` returns the exact line
  including `\r\n`, and the start time of every byte.
- `send_and_read`: starts the line reader **before** sending the command (the reply's
  first start bit begins ~0.5 bit after the stop-bit mid-sample of the EOL byte, i.e.
  while the host is still finishing the EOL stop bit).
- Watchdog: every reply read has a 40 ms timeout (`REPLY_TIMEOUT_NS`); on timeout the
  test fails with `CHECK ... FAIL ... timeout` (no hang).

## Tests and coverage

| Test | Covers | Key CHECK names |
|---|---|---|
| `test_01_uart_phy` | TX frame start bit/8 data LSB-first/no parity/stop bit for 0x55,0x00,0xA3,0xFF,0x81; bit time exactly 868 cycles (start edge → `done` = 86800 ns); `busy`/idle; RX busy, 5 fixed + 2 seed-random bytes; bad stop bit → `valid=0, framing_error=1` and resync; wrong baud (57600) → framing error, no valid | `uart_tx_frame_*`, `uart_tx_bit_time_868_cycles_*`, `uart_rx_busy_high_mid_frame_*`, `uart_rx_data_all_bytes`, `uart_rx_bad_stop_*`, `uart_rx_resync_after_framing_error`, `uart_rx_wrong_baud_*` |
| `test_02_reset_defaults` | reset values: `window_ms=20`, `compute_enabled=1`, `mon_en=1`, all counters/err/pulses 0; port widths (`err_flags` 16, `window_ms` 16, `st_rxL` 32, `timestamp_ms` 32); all TX idle high | `reset_*`, `port_width_*`, `uart_tx_idle_high_after_reset` |
| `test_03_ping_version_help_eol_case` | `PING`→`OK PONG`, `VERSION?`→`OK VERSION 2.0`, `HELP`→full 97-char command list; `\n`, `\r\n`, `\r`; lowercase/mixed case; empty lines ignored; two commands back-to-back in one burst (`PING\nVERSION?\n`) | `cmd_ping_lf`, `cmd_ping_lower_crlf`, `cmd_ping_mixed_case`, `cmd_ping_cr_only_rtl_behaviour`, `cmd_version_lf`, `cmd_version_lower_crlf`, `cmd_help_lf`, `cmd_help_lower_crlf`, `empty_lines_no_response`, `cmd_after_empty_lines_ping`, `back_to_back_ping_version` |
| `test_04_status_stats` | `STATUS?` exact single-line string, field order `run init ddr camL camR hdmi lut sgm_ready busy rect_busy candidate err=<8 uppercase hex>` with status bits 0x5A3 then 0x7FF then 0 (sticky err accumulates to 0x7FF); `STATS?` exact full field order with zero counters, `window_ms=20`, `last_dt_ms=12345`; `last_dt_ms=0xDEADBEEF` printed as u32 3735928559 | `cmd_status_pattern_0x5A3`, `cmd_status_all_ones`, `cmd_stats_zero_counters`, `cmd_stats_last_dt_u32`, `cmd_status_all_zero_bits`, `err_set_sticky_bits` |
| `test_05_thresh` | `THRESH?` default 20; `THRESH=0` accepted/stored/reported; `THRESH=1000` accepted (also with leading zeros `THRESH=0000001000`); every numeric value > 1000 → `ERR RANGE` with `window_ms` unchanged: `1001`, `65535`, `65536`, `65539`, `65540`, `999999999`, `1001000000000000`, 55-digit string (**BUG-01 fixed**, see `BUG.md`); `abc`/`-1`/empty/`12x`/` 5` → `ERR ARG` (value kept); lowercase + leading zeros `thresh=0025` → 25; restore 20 | `thresh_query_default_20`, `thresh_zero_ok`, `thresh_zero_persisted`, `thresh_max_1000_ok`, `thresh_1000_persisted`, `thresh_leading_zeros_1000_ok`, `thresh_1001_err_range`, `thresh_range_keeps_old_value`, `thresh_query_after_range_err`, `thresh_65535_err_range`, `thresh_65536_err_range`, `thresh_65536_keeps_window_ms_1000`, `thresh_65539_err_range`, `thresh_65540_err_range`, `thresh_999999999_err_range`, `thresh_overflow_then_more_digits_err_range`, `thresh_55_digits_err_range`, `thresh_range_errors_keep_value_1000`, `thresh_non_digit_err_arg`, `thresh_negative_err_arg`, `thresh_empty_err_arg`, `thresh_trailing_junk_err_arg`, `thresh_space_err_arg`, `thresh_errors_keep_value`, `thresh_lowercase_leading_zeros`, `thresh_25_port`, `thresh_query_25`, `thresh_restore_20` |
| `test_06_start_stop_abort` | `STOP` (run 1→0, 1-cycle `stop_pulse`), `STOP` again (idempotent, run stays 0), `START` (run 0→1, `start_pulse`), lowercase `start` again (idempotent), `ABORT` from run (run=0, `abort_pulse`, `st_aborts` 1), `ABORT` idle again (`st_aborts` 2), `STOP` doesn't count as abort, `THRESH=7` persists through `START`/`STOP`/`ABORT` | `cmd_stop`, `stop_clears_run`, `stop_pulse_once`, `cmd_stop_again_idempotent`, `cmd_start`, `start_sets_run`, `cmd_start_again_idempotent_lowercase`, `cmd_abort_from_run`, `abort_clears_run`, `abort_counted_in_stats`, `cmd_abort_again_idle_idempotent`, `abort_again_counts_each_time`, `thresh_set_7_before_abort`, `cmd_start_before_stop`, `cmd_stop_not_abort`, `stop_does_not_increment_aborts`, `cmd_start_before_abort`, `cmd_abort_preserves_config` |
| `test_07_stats_events_clrstat` | `THRESH=321`; `STOP`; sticky err OR (0x02A5 then 0x0100 → 0x03A5); inject pulse counts rxL=3 rxR=2 paired=5 rej_window=1 drop_busy=2 drop_superseded=1 rect_done=4 sgm_started=1 sgm_done=3 cam_ovfL=2 cam_ovfR=1 raw_starve=1 bus_err=2; 2×`ABORT` → aborts=2; `STATS?` exact full line; `STATUS?` with `status_bits=0x155` and `err=000003A5`; more err (0x0400); `CLRSTAT` → `OK CLRSTAT`, 1-cycle `clrstat_pulse`, `err_flags=0`, all 14 counters 0, `window_ms=321`/`run=0` unchanged, `last_dt_ms=12345` retained; `STATS?`/`STATUS?`/`THRESH?` after clear; `START` works after `CLRSTAT` | `cmd_stats_after_events`, `stats_port_*_after_events`, `cmd_status_after_events_sticky_err`, `cmd_clrstat`, `clrstat_clears_*`, `clrstat_keeps_threshold_and_run`, `cmd_stats_after_clrstat`, `cmd_status_after_clrstat_err_zero`, `thresh_query_after_clrstat`, `start_after_clrstat` |
| `test_08_errors_limits` | unknown commands (`FOO`, `PINGX`, `PING `, ` HELP`, `STATUS` w/o `?`) → `ERR CMD`; `MON=2`, `MON=x`, `MON=01` → `ERR ARG`; `MON=` → `ERR CMD` (RTL line-length quirk, `BUG.md` §observations); 64 data bytes → `ERR LINE`; next `PING` OK; exactly 63 data bytes accepted → `ERR CMD`; 64 bytes with valid command prefix → `ERR LINE`; overflow line + `PING` in one burst → `ERR LINE` then `OK PONG` in order; 70 bytes CRLF → `ERR LINE` | `cmd_unknown_foo_err_cmd`, `cmd_ping_trailing_space_err_cmd`, `cmd_mon_2_err_arg`, `cmd_mon_empty_err_cmd`, `cmd_mon_x_err_arg`, `line_64_chars_err_line`, `cmd_recovers_after_err_line`, `line_63_chars_accepted_err_cmd`, `line_64_chars_valid_prefix_err_line`, `overflow_then_ping_replies_in_order`, `line_70_chars_crlf_err_line` |
| `test_09_ms_tick` | `soc_ms_tick #(125 MHz)` real `soc_top` params: reset 0; 3 ticks: timestamp 1/2/3, `tick` high for exactly one `clk125` cycle; first tick 1 ms ±100 ns after reset release; period exactly 1,000,000 ns = 125,000 cycles; 32-bit timestamp port | `ms_tick_timestamp_width_32`, `ms_tick_ts_increment_1..3`, `ms_tick_is_one_clk_pulse_1..3`, `ms_tick_first_tick_1ms`, `ms_tick_period_1ms_1..2`, `ms_tick_period_125000_cycles` |
| `test_10_mon` | **Accel shell** (`u_mon_accel`): `THRESH=77`; injected events rxL=1 paired=2 rect_done=1 sgm_done=1 + `last_dt_ms=4321`; first `$STAT` line at 20 ms (2,000,000 clocks) ±400 ns, exact full line with prefix `$STAT rxL=` and all 16 fields, ends `\r\n`; a `PING` sent mid-line is answered only after the complete `$STAT` line; 2nd `$STAT` exactly 20 ms later, same fields; `MON=0` → `OK MON 0`, `mon_en=0`, no TX for 24 ms spanning 2 monitor ticks; `MON=1` → `OK MON 1`, next `$STAT` at the 4th period boundary with same fields. **Main 100 MHz shell**: `mon_en` default 1; `MON=0`/`MON=1` replies and port; idempotent `MON=1`; `MON=2`/`MON=01` → `ERR ARG` (`mon_en` unchanged); lowercase `mon=0`; restore `MON=1` | `stat_line_1_atomic_exact_fields`, `stat_line_1_prefix_dollar_STAT`, `stat_line_1_first_period_20ms`, `cmd_sent_mid_stat_line_replied_after_complete_line`, `stat_line_2_repeat_fields`, `stat_line_2_period_2M_cycles`, `mon_accel_zero_reply`, `stat_suppressed_when_mon0`, `mon_accel_one_reply`, `stat_line_3_resumes_exact_fields`, `stat_line_3_next_tick_after_reenable`, `cmd_mon_0`, `cmd_mon_1`, `cmd_mon_2_err_arg`, `cmd_mon_lowercase_0` |

### `$STAT` acceleration (explicit, not faked)

The shell's monitor divider is `localparam MON_DIV = CLK_HZ` with a 27-bit counter
(`soc_cmd_shell.sv` lines 495, 537). At the real 100 MHz instance the period is
100,000,000 clocks = 1 s of sim time. iverilog runs this design at ≈1.0–1.1 ms of
simulated time per wall second (measured in this run), so a single real 1 s wait would
cost **~15 min** on its own — longer than the 10 min budget. Therefore:

- the main `u_cmd_shell` **always** runs with the real 100 MHz / 115200 parameters
  (all commands, STATUS/STATS, MON=0/1 replies, `mon_en` port, etc.);
- `u_mon_accel` is the **same RTL file**, same 100 MHz clock, with
  `CLK_HZ=2_000_000, BAUD=2_305` → `DIV=(2_000_000+1152)/2305=868`, **identical
  divider to the real instance** (so every byte's frame timing/FSM cycle behaviour is
  identical), and `MON_DIV=2_000_000` clocks. Measured: first `$STAT` at exactly
  `MON_DIV` clocks after reset release (20 ms ±400 ns), period between consecutive
  `$STAT` lines exactly `2_000_000` clocks (±400 ns), `MON=0` suppresses 2 ticks,
  `MON=1` resumes at the next period boundary.
- The relation "period = `CLK_HZ` clocks = 1000 × `CLK_HZ/1000`" is therefore verified
  on the real divider logic; the only unexecuted part is the literal 100,000,000-clock
  wait on the real instance. This is recorded under LIMITATION.

## How to run

```bash
# WSL Ubuntu, from hw/soc/sim/cocotb/
python3 p1_uart_cmd/run.py                    # default seed 20261222 (full suite, ~6-7 min)
python3 p1_uart_cmd/run.py --seed 7           # any fixed seed (also fed to random RX payloads)
python3 p1_uart_cmd/run.py --testcase test_05_thresh   # quick debug of one test
```

Build dir: `~/sgm_sim/p1/p1_uart_cmd/sim_build` (WSL-internal, never built under `/mnt/e`).
RTL sources are copied into `<build_dir>/sources` on each run. Output goes to stdout
and `run.log`; `results.xml` stays in `<build_dir>/results.xml`. Exit code 0 = PASS.

## Real result

Final full run after the BUG-01 fix (P1-FIX-2/task-9; 2026-12-22, WSL Ubuntu,
cocotb 2.1.0, iverilog 12.0; run from `hw/soc/sim/cocotb/`):

```
python3 p1_uart_cmd/run.py --seed 20261222
exit code 0
tests=11 failures=0
TEST_RESULT P1-07 PASS seed=20261222 cycles=411416280 wall_s=384.69 test=p1_uart_cmd
```

- `results.xml`: 11 testcases (10 verification tests + `test_zz_sim_end`), 0 failures,
  sim time 411,416,280.28 ns (411.42 ms); cocotb wall time 368.77 s, runner wall 384.69 s.
- **245 `CHECK ... PASS` lines, 0 FAIL**, complete cocotb log + CHECK lines + the
  `TEST_RESULT` line are in `run.log` (307 lines, ~16.6 KB; stdout is an exact copy).
- Per-test simulated-time checkpoints (end of each test):

| Test | sim time at end (ns) | delta (ms sim) |
|---|---:|---:|
| `test_01_uart_phy` | 1,540,177.82 | 1.54 |
| `test_02_reset_defaults` | 1,540,307.82 | 0.0001 |
| `test_03_ping_version_help_eol_case` | 32,558,310.28 | 31.02 |
| `test_04_status_stats` | 99,532,890.28 | 66.97 |
| `test_05_thresh` | 151,248,060.28 | 51.72 |
| `test_06_start_stop_abort` | 166,432,040.28 | 15.18 |
| `test_07_stats_events_clrstat` | 233,963,200.28 | 67.53 |
| `test_08_errors_limits` | 282,264,060.28 | 48.30 |
| `test_09_ms_tick` | 285,264,164.00 | 3.00 |
| `test_10_mon` | 411,416,280.28 | 126.15 |
| `test_zz_sim_end` | 411,416,280.28 | 0 |

Measured simulation throughput in this environment: ≈1.0–1.3 ms simulated per wall
second for this design (411.42 ms / 384.69 s ≈ 1.07 ms/s on the final run including
compile), which is why the real 1 s `$STAT` wait was replaced by the parameterised
accel instance (below).

## LIMITATION / not covered here

1. **`$STAT` 1000 ms**: real 1 s (`100,000,000` clocks at 100 MHz) was not waited in
   sim (would be ~15 min alone); period/gating verified on `u_mon_accel` with the
   same RTL divider logic and `MON_DIV=CLK_HZ` parameter (see above). The real
   100 MHz instance's `$STAT` line is therefore not observed directly.
2. **`soc_stats` event sources / `status_bits` composition in `soc_top`** are not in
   this unit test: the 125 MHz→100 MHz toggle synchroniser `soc_event_sync`, the
   `err_set_w` mapping (`ev_cam_ovfL/R` → ERR_CAM_OVF, bus/SGM/rect/display error
   levels), and the `cmd_status_bits` composition (`busy = br_busy|fill_busy|…`,
   `init = ddr&sgm_ready&lut`, …) are verified by other units / P3-P4. Here the
   events, `err_set`, `status_bits`, `last_dt_ms` are injected directly at the
   `soc_stats`/`soc_cmd_shell` ports (same port-level behaviour as top).
3. **`THRESH=0` pairing semantics** ("never forms a valid pair") lives in
   `soc_frame_mgr` (P1-04/A3); P1-07 verifies the command shell accepts, stores
   (`window_ms=0`), reports it, and that `STATS?` shows `window_ms=0`.
4. **`START/STOP/ABORT` downstream effects** (compute sequencer, SGM abort/flush,
   candidate clearing) are outside P1-07; verified here: reply, `compute_enabled` run
   bit, one-cycle pulses, `aborts` count, idempotence, config persistence.
5. **UART RX overrun / `ERR_UART_OVF` (bit 10, optional)** is not implemented in
   `soc_uart_rx` (only `framing_error`, data dropped) — no overrun behaviour to test;
   framing error and wrong baud are tested.
6. **`THRESH` out-of-range classification**: BUG-01 is **fixed** (P1-FIX-2/task-9);
   the golden is now the specification: any all-digit value > 1000 → `ERR RANGE`
   with `window_ms` unchanged, non-digit → `ERR ARG`. See `BUG.md` for the root
   cause, the generator/RTL diff and the regression evidence.
7. iverilog prints one benign warning: `soc_cmd_shell.sv:503: sorry: constant selects
   in always_* processes are not currently supported (all bits will be included).`
   It does not affect simulation results (all checks pass).
8. Single full suite runs ~5–7 min wall (measured 395.6 s, 314.8 s, 384.7 s; the largest parts are the long
   STATUS/STATS replies over real 115200 baud and the accelerated 4-period monitor
   test). No per-test timeout beyond the 40 ms reply watchdog; cocotb has no global
   sim timeout.
