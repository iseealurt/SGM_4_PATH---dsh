# P1-07 (p1_uart_cmd) — suspected RTL bug / RTL-vs-document notes

No RTL was modified. Golden replies in the tests follow the **actual RTL**; the
checks listed below are marked `*_bug_*` in `test_uart_cmd.py` and print PASS
when the RTL exhibits the buggy behaviour (they are evidence, not endorsements).

## BUG-01 (confirmed, medium): `THRESH=65536..65539` wraps in 16 bits and is accepted as `OK THRESH 0..3`

- **RTL**: `hw/soc/rtl/soc_cmd_shell.sv` lines 581–595 (`P_PARSE`), guard at line 585
  `if (parse_val > 16'd6553) parse_bad <= 1'b1;` before
  `parse_val <= parse_val * 16'd10 + {12'd0, parse_ch[3:0]};` (line 586), with
  `parse_val` only 16 bits wide (line 488) and `P_APPLY` range check `> 16'd1000`
  at line 600. Generator source: `hw/soc/tools/gen_cmd_shell.py` lines 448–462, 463–469.
- **Why it breaks**: the pre-multiply guard allows `parse_val == 6553` (should be
  `>= 6554` / a wider accumulator). The next digit `6..9` produces
  `65536..65539`, which is truncated to `0..3` by the 16-bit assignment; `parse_bad`
  stays 0 and the (now tiny) value passes the `> 1000` range check.
- **Observed (cocotb, iverilog 12.0, real `u_cmd_shell` instance, 100 MHz / 115200)**:
  - `THRESH=65539\n` → reply `OK THRESH 3\r\n`, `window_ms` becomes `3`
    (CHECK `thresh_65539_rtl_bug_wraps_to_3`, `thresh_65539_sets_window_ms_3_bug`).
  - `THRESH=65536\n` → reply `OK THRESH 0\r\n`, `window_ms` becomes `0`
    (CHECK `thresh_65536_rtl_bug_wraps_to_0`, `thresh_65536_sets_window_ms_0_bug`).
  - Values with the same meaning via leading zeros (e.g. `THRESH=000065536`) behave
    the same (parse_val is unchanged by leading zeros).
- **Expected per SOC_SPEC §13.2**: "`THRESH=<n>` 设置阈值，十进制 0..1000 ms；越界
  `ERR RANGE`" → `65536..65539` are out of range and must be `ERR RANGE` (and
  `window_ms` must stay unchanged).
- **Related inconsistency (same parser, no wrap)**: `1001..65535` → `ERR RANGE`
  (verified for 1001, 65535), but `65540` and above (e.g. `65540`, `999999999`)
  → `ERR ARG` because `parse_bad` is set at the 5th digit (`6554 > 6553`) — also
  not `ERR RANGE` as the spec wording implies. The test asserts the actual RTL
  replies (`thresh_65540_parse_overflow_err_arg`, `thresh_999999999_err_arg`).
- **Suggested RTL fix (not applied)**: widen `parse_val` (e.g. 20 bits) or change the
  guard to `>= 6554`; keep the `> 1000` check in `P_APPLY` for `ERR RANGE` and treat
  parse overflow (too many digits / overflow) consistently as `ERR RANGE` for
  numeric-but-out-of-range input. Regenerate `soc_cmd_shell.sv` via
  `tools/gen_cmd_shell.py` after fixing the generator.
- **Reproduce**: `cd hw/soc/sim/cocotb && python3 p1_uart_cmd/run.py --testcase test_05_thresh`
  (~40 s); see `run.log` CHECK lines above.

## RTL-vs-document observations (not necessarily bugs; golden = actual RTL)

1. **`MON=` (4 chars) → `ERR CMD`**, while `MON=x` (5 chars) → `ERR ARG`,
   `MON=2` → `ERR ARG`, `MON=01` → `ERR ARG`. `match_kind` (`soc_cmd_shell.sv`
   lines 422–423) only matches `MON=` when `len == 5` or `len >= 5`; a 4-char
   `MON=` line falls through to unknown command. `THRESH=` (7 chars) does give
   `ERR ARG` (line 421). Checks: `cmd_mon_empty_err_cmd`, `cmd_mon_x_err_arg`.
2. **`\r` alone is treated as a line terminator** (`soc_uart_line_rx.sv` line 16:
   EOL = LF or CR; CRLF counts as one terminator because the LF after a reset
   count is ignored). Spec §13.1 only promises `\n` or `\r\n`; the RTL is a
   superset. Verified by `cmd_ping_cr_only_rtl_behaviour`.
3. **Line length**: a line with **63 data bytes + EOL** (64 bytes incl. newline) is
   accepted; **64 data bytes + EOL** overflows → `ERR LINE`. This matches the
   spec wording "单行最大64字符（含换行）"; `soc_uart_line_rx.sv` comment "Max 64
   bytes including newline" refers to the EOL-inclusive limit.
4. **`UART` RX framing error**: `soc_uart_rx.sv` sets `framing_error=1, valid=0`
   and drops the byte (data still loaded); the shell ignores `framing_error`, so a
   bad frame never reaches the line assembler. Bit 10 `ERR_UART_OVF` is optional
   and not implemented (no RX overrun flag in RTL).
5. **`CLRSTAT` does not clear `last_dt_ms`**: it is a live input snapshot
   (2-flop synchronised from `last_dt_ms`), not a counter; verified retained
   `12345` after `CLRSTAT` while all counters / `err_flags` cleared and
   `window_ms=321`, `compute_enabled=0` unchanged.
6. **`ABORT` counts every execution** (including when idle / not running):
   `ev_abort` is wired to `abort_pulse` (as in `soc_top.sv` line 1443), so
   `st_aborts` increments on each `ABORT` command; `STOP` does not. Verified.
7. **`soc_ms_tick` placeholder**: `DIV = CLK_HZ / 1000` truncates if `CLK_HZ` is not
   a multiple of 1000; with the real 125 MHz (`soc_top`) DIV = 125000 exactly and
   the tick period measured 1,000,000 ns (125,000 cycles) exactly.
8. **UART bit timing**: `DIV=(CLK_HZ+BAUD/2)/BAUD` = 868 cycles at 100 MHz/115200
   (one bit = 8.68 us vs ideal 8.68056 us, -0.0064 %); frame = 10 bits =
   86,800 ns measured from start edge to `done` (unit test PASS).
