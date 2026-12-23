# P1-07 (p1_uart_cmd) — RTL bug / RTL-vs-document notes

## BUG-01 — **FIXED** (P1-FIX-2 / task-9, authorized by A0): `THRESH=<numeric >1000>` 16-bit wrap was accepted as `OK THRESH 0..3`

- **Status**: FIXED in `hw/soc/tools/gen_cmd_shell.py` + regenerated
  `hw/soc/rtl/soc_cmd_shell.sv`; regression test updated to the specified behaviour
  and re-run PASS. No other RTL/file was changed.
- **Original RTL (before fix)**: `soc_cmd_shell.sv` `P_PARSE` (now lines 581–600):
  `if (parse_val > 16'd6553) parse_bad <= 1'b1; else parse_val <= parse_val*10 + digit;`
  with a 16-bit `parse_val`. Because the pre-multiply guard allowed `parse_val == 6553`,
  the next digit 6..9 produced 65536..65539 which truncated to 0..3 and passed the
  `P_APPLY` `> 1000` range check (`window_ms` was overwritten).
  Observed before fix (real 100 MHz `u_cmd_shell`): `THRESH=65536` → `OK THRESH 0`
  (`window_ms=0`), `THRESH=65539` → `OK THRESH 3` (`window_ms=3`); `THRESH=65540` /
  `999999999` → `ERR ARG` although the spec wants `ERR RANGE` for numeric out-of-range.
- **Fix (generator source `hw/soc/tools/gen_cmd_shell.py`, P_PARSE emission block)**:
  numeric characters are always legal; while `parse_val <= 1000` the accumulator does
  `parse_val <= parse_val*10 + digit` (max computed value = 1000*10+9 = 10009, fits
  16 bits, cannot overflow); once `parse_val > 1000` the accumulator is frozen
  (no multiply/add) and only non-digit characters set `parse_bad`. `P_APPLY`'s
  `> 1000` check is unchanged and returns `ERR RANGE` without writing `window_ms`;
  non-digit / negative / empty / trailing-junk forms still end in `ERR ARG`.
  Generator reproduces the pre-fix `soc_cmd_shell.sv` byte-for-byte (verified with
  `cmp`: md5 `8eb1958b75cb05cff456de3b2d791727` before the change); after the change
  the only RTL diff is the P_PARSE block (11 changed lines, 39222 bytes vs 38889).
- **Resulting semantics (all verified by `test_05_thresh` on the fixed RTL)**:
  - `0..1000` valid including leading zeros (`THRESH=0000001000` → `OK THRESH 1000`,
    `thresh=0025` → `OK THRESH 25`), `THRESH=0` accepted/stored.
  - Numeric value > 1000 → `ERR RANGE`, `window_ms` unchanged:
    `1001`, `65535`, `65536`, `65539`, `65540`, `999999999`,
    `1001000000000000` (digits after the accumulator froze), 55-digit string
    (`THRESH=` + 55×`9`, 62 data bytes, within the 63-byte line limit).
  - Non-numeric / `-1` / empty / `12x` / ` 5` → `ERR ARG`, `window_ms` unchanged.
- **Regression evidence** (fixed RTL, cocotb 2.1.0 + iverilog 12.0, WSL, full run
  `python3 p1_uart_cmd/run.py --seed 20261222`): exit code 0, 11 testcases all pass,
  **245 `CHECK ... PASS`, 0 FAIL**:
  `TEST_RESULT P1-07 PASS seed=20261222 cycles=411416280 wall_s=384.69 test=p1_uart_cmd`
  (full log in `run.log`); key CHECK lines (all PASS in `run.log`):
  ```
  CHECK thresh_leading_zeros_1000_ok PASS
  CHECK thresh_1001_err_range PASS
  CHECK thresh_range_keeps_old_value PASS
  CHECK thresh_65535_err_range PASS
  CHECK thresh_65536_err_range PASS
  CHECK thresh_65536_keeps_window_ms_1000 PASS
  CHECK thresh_65539_err_range PASS
  CHECK thresh_65540_err_range PASS
  CHECK thresh_999999999_err_range PASS
  CHECK thresh_overflow_then_more_digits_err_range PASS
  CHECK thresh_55_digits_err_range PASS
  CHECK thresh_range_errors_keep_value_1000 PASS
  CHECK thresh_non_digit_err_arg PASS
  CHECK thresh_negative_err_arg PASS
  CHECK thresh_empty_err_arg PASS
  CHECK thresh_trailing_junk_err_arg PASS
  CHECK thresh_space_err_arg PASS
  CHECK thresh_errors_keep_value PASS
  CHECK thresh_lowercase_leading_zeros PASS
  CHECK thresh_25_port PASS
  CHECK thresh_query_25 PASS
  CHECK thresh_restore_20 PASS
  ```
  (The old bug-characterisation checks `thresh_65536_rtl_bug_wraps_to_0`,
  `thresh_65539_rtl_bug_wraps_to_3`, `thresh_65536_sets_window_ms_0_bug`,
  `thresh_65539_sets_window_ms_3_bug`, `thresh_65540_parse_overflow_err_arg`,
  `thresh_999999999_err_arg` were replaced by the spec-based checks above.)
- **Reproduce**: `cd hw/soc/sim/cocotb && python3 p1_uart_cmd/run.py --testcase test_05_thresh`
  (~35 s) or the full suite (see README).

## RTL-vs-document observations (not bugs / still actual-RTL golden)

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
