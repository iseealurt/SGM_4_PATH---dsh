# P1-01 — SCCB write master + OV5640 register-init controller (cocotb)

Cocotb 2.1.0 + Icarus Verilog 12.0 verification of the camera control front-end.
No RTL was modified.  No Verilator / SystemVerilog testbench is used.

| DUT (unmodified RTL from `hw/soc/rtl/`) | role |
|---|---|
| `soc_sccb_wr` | bit-level SCCB (I2C-like) 4-byte write master: `{0x78, addr[15:8], addr[7:0], data}` on open-drain `scl_oe`/`sda_oe`/`sda_in` |
| `soc_ov5640_init` | power-up controller: reset pulse, wait, 254-entry register table, NACK retry, watchdog, `done`/`error`, `cam_rst_n` |
| `soc_ov5640_table` | 254-entry `{addr[15:0], data[7:0]}` combinational table (used by init; parsed independently as golden) |

## Files

| file | purpose |
|---|---|
| `run.py` | runner: copies RTL to `~/sgm_sim/p1/p1_sccb_init/src`, builds 3 elaborations under `~/sgm_sim/p1/p1_sccb_init/sim_build/`, runs the cocotb tests, parses `results_*.xml`, writes `run.log`, prints the single `TEST_RESULT` line |
| `test_sccb_wr.py` | `soc_sccb_wr` bit-level protocol tests (TICK_DIV=4 build) |
| `test_sccb_250k.py` | `soc_sccb_wr` default divider (TICK_DIV=100 → 250 kHz) test |
| `test_ov5640_init.py` | `soc_ov5640_init` + table + sccb: table, happy path 254 entries, NACK failure, retry/recover, watchdog (accelerated build) |
| `sccb_model.py` | local SCCB slave model on the open-drain pins (wired-AND line, ACK on 9th SCL high, per-transaction/per-byte NACK injection, edge-time/byte capture), `scl_metrics()`, `Checker` |
| `run.log` | last real run (default seed 20261222) |
| `results_*.xml` | cocotb xUnit results of the three builds from the last run |

Self-contained: the shared `cocotb/lib` (A1) did not exist yet when this test
was written; `sccb_model.py` is the local equivalent and nothing outside this
directory is imported.

## How to run

```bash
# WSL Ubuntu; from hw/soc/sim/cocotb
python3 p1_sccb_init/run.py                # default seed 20261222
python3 p1_sccb_init/run.py --seed 1       # any integer seed (only feeds the RNG/log)
echo $?                                    # 0 = PASS, 1 = FAIL
```

`run.py` is location-independent (`Path(__file__)`), copies all sources out of
`/mnt/e` into WSL's home (`~/sgm_sim/p1/p1_sccb_init/`) and builds only there.
Everything printed (build logs, cocotb logs, `CHECK` lines, summary) is also
written to `p1_sccb_init/run.log`.  Exactly one `TEST_RESULT` line is printed,
as the last line of stdout:

```
TEST_RESULT P1-01 PASS seed=20261222 cycles=1000560 wall_s=10.62 test=p1_sccb_init
```

## Builds and acceleration parameters

| build | toplevel | parameters (via runner `parameters=`, RTL untouched) | test module |
|---|---|---|---|
| `sccb_fast` | `soc_sccb_wr` | `TICK_DIV=4` | `test_sccb_wr` |
| `sccb_250k` | `soc_sccb_wr` | `TICK_DIV=100` (RTL default) | `test_sccb_250k` |
| `ov5640_init` | `soc_ov5640_init` | `CLK_HZ=1_000_000`, `RST_LOW_US=10`, `RST_WAIT_US=20`, `WR_GAP_US=2`, `RESET_GAP_US=6`, `RETRY_MAX=3` | `test_ov5640_init` |

* Bit-level tests use `TICK_DIV=4` (1 bit = 4 ticks × 4 clk × 10 ns = 160 ns)
  to keep the many transactions short.  The real divider `TICK_DIV=100`
  @ 100 MHz is verified unchanged in the `sccb_250k` build for a complete
  write (SCL period exactly 4000 ns / high 2000 ns / low 2000 ns → 250.0 kHz).
* `ov5640_init` acceleration (same approach as the old golden
  `tb_ov5640_init.sv`): the clock stays 100 MHz (10 ns), but `CLK_HZ=1 MHz`
  makes the RTL's `US = CLK_HZ/1e6 = 1`, so the internal `soc_sccb_wr`
  `TICK_DIV=1` (one SCCB tick = one clk; protocol bit timing is verified at
  TICK_DIV=4 and 100 in the other two builds).  Reset/gap delays are shortened
  to 10 / 20 / 2 / 6 clk.  `RETRY_MAX=3` instead of 8.
  **No table entry is skipped:** all 254 entries are checked one by one at the
  pins.  Measured: START→START interval 1560 ns (156 clk) for normal entries
  and 1600 ns after entry 1 (`0x3008=0x82`, +40 ns = RESET_GAP−WR_GAP = 4 clk);
  first SCCB START 360 ns (36 clk) after the start pulse.
* **Watchdog**: `TMR_LAST` is a fixed `29'h1FFF_FFFF` (~5.4 s @ 100 MHz =
  536,870,912 clk) and is not a parameter.  The watchdog test deposits the
  internal `tmr` counter to `TMR_LAST-5` via VPI (`dut.tmr.value = …`, read
  back after 1 ns to confirm it stuck) while the FSM is in its reset-low phase;
  the unmodified RTL compare `tmr == TMR_LAST` then fires within a few cycles
  and sets `error=1, busy=0, cam_rst_n=0`, terminal.  This only shortens the
  wait, it does not alter the RTL.
* The two SCCB builds and the init build are separate elaborations of the
  unmodified RTL modules.

## Verification points (`CHECK <name> PASS/FAIL` lines in `run.log`)

### `test_sccb_wr_protocol` (build `sccb_fast`, TICK_DIV=4) — 28 CHECKs
* Reset/idle: `scl_oe=0, sda_oe=0, busy=0, done=0`; lines released after each transaction.
* Transaction 1 (`addr=0x3103, data=0x11`, slave ACKs):
  * START condition (SDA falls while SCL high) and STOP (SDA rises while SCL high) observed by the slave;
  * bytes on the wire `[0x78, 0x31, 0x03, 0x11]` (7-bit device address 0x3C + W as `0x78`, addr hi, addr lo, data);
  * all four bytes ACKed on the 9th SCL high (`acks == [0,0,0,0]`), `nack=0` at `done`;
  * master releases `sda_oe` during every ACK clock (`ack_master_released`), open-drain: whenever `sda_oe=1` the bus reads 0, never driven high;
  * 36 SCL bit clocks + the extra STOP-setup rise: 35 periods all 160 ns, 36 high times all 80 ns, 35 bit-to-bit low times all 80 ns (2 ticks each at TICK_DIV=4);
  * `busy` is high during the transaction; `done` is a single-cycle pulse with `busy` low; lines released after.
* Transaction 2 (slave never ACKs): all four bytes still sent on the wire, 9th clock high (NACK) for all, `nack=1` at `done`, `done` still pulses, lines released.
* Transaction 3 (only data byte 3 NACKed): `acks=[0,0,0,1]`, `nack=1` (sticky flag: any byte NACK).
* Transaction 4: `start` pulsed while busy is ignored (one transaction only, original payload kept, `nack` cleared for the new transaction and `nack=0`); no second `done`.

### `test_sccb_wr_250khz_default_divider` (build `sccb_250k`, TICK_DIV=100) — 10 CHECKs
* Full write `0x3821/0x00`: bytes, all ACK, `nack=0`, 36 bit clocks (+STOP rise), SCL period exactly 4000 ns (all 35 periods), high exactly 2000 ns, low exactly 2000 ns, average frequency 250.0 kHz (within 1 %), transaction duration ~150 µs.

### `test_ov5640_init` table / anchor checks — 6 CHECKs
* Table parsed from `hw/soc/rtl/soc_ov5640_table.sv` (`8'd<idx>: entry = 24'h…`): exactly 254 entries, indices 0..253, entry 0 = `0x3103/0x11`, entry 1 = `0x3008/0x82`, entry 253 = `0x3821/0x00`, single software-reset entry (idx 1).

### `test_init_happy_path_254_entries` — 30 CHECKs
* `cam_rst_n` low during reset-low (~10 clk), rises once, stays 1; busy high during init.
* 254 START and 254 STOP conditions at the pins, alternating; every transaction is 4 bytes; every byte ACKed; master releases SDA on every ACK; 36 SCL bit clocks per transaction; SCL period 4 clk high 2 clk for all 254.
* **All 254 entries compared one-by-one with the parsed RTL table**: `{0x78, addr_hi, addr_lo, data}` in order idx 0→253 (first `0x3103/0x11`, last `0x3821/0x00`).
* START→START interval constant (156 clk) except after the software-reset entry idx 1 (160 clk = +4 clk = RESET_GAP−WR_GAP); reset-wait phase before the first write (36 clk to first START).
* At end: `done=1`, `error=0`, `busy=0`, `cam_rst_n=1`, lines released; `done` stays 1 for 500 more cycles, no further SCCB activity.

### `test_init_nack_permanent_error` — 11 CHECKs
* Slave ACKs only tx 0..2; entry 3 (`idx=3`) is NACKed on all 3 attempts: total attempts = 3 + RETRY_MAX = 6; attempts 4..6 all repeat entry 3's address/data with 9th-clock NACK; then `error=1`, `done=0`, `busy=0`, `cam_rst_n=0`, pins released; `error` sticky, re-pulsing `start` starts nothing, `done` never asserts.

### `test_init_nack_retry_then_recover` — 14 CHECKs
* NACK tx ids {10, 11} (entry 10, attempts 1–2) and {202} (entry 200, attempt 1), everything else ACKed. Expected attempt list = 254 normal + 2 retries of entry 10 + 1 retry of entry 200 = **257** transactions: `[0..9, 10,10,10, 11..199, 200,200, 201..253]`, each checked address/data against the table; NACKed attempts have `acks=[1,1,1,1]`, successful retries `[0,0,0,0]`; entry 10 succeeds on its 3rd (last allowed, `RETRY_MAX=3`) attempt; `q` retry counter reset after success (entry 200 gets its own retry budget); final `done=1, error=0, busy=0, cam_rst_n=1`.

### `test_init_watchdog_timeout` — 11 CHECKs
* `tmr` deposit accepted and read back (`watchdog_counter_deposit_supported`), no error before; within a few cycles `error=1`, `done=0`, `busy=0`, `cam_rst_n=0`, pins released, at most 1 SCCB transaction started; `error` sticky, no activity in the following 500 clk, `done` never set.

## Result of the recorded run (2026-12-22)

Command (from `hw/soc/sim/cocotb`, WSL Ubuntu 24.04):

```bash
python3 p1_sccb_init/run.py
# exit code 0
```

```
RESULT [sccb_fast]   test_sccb_wr_protocol: PASS
RESULT [sccb_250k]   test_sccb_wr_250khz_default_divider: PASS
RESULT [ov5640_init] test_table_source_matches_golden_anchors: PASS
RESULT [ov5640_init] test_init_happy_path_254_entries: PASS
RESULT [ov5640_init] test_init_nack_permanent_error: PASS
RESULT [ov5640_init] test_init_nack_retry_then_recover: PASS
RESULT [ov5640_init] test_init_watchdog_timeout: PASS
=== P1-01 summary ===
  testcases=7 passed=7 sim_ns=1000560
TEST_RESULT P1-01 PASS seed=20261222 cycles=1000560 wall_s=10.62 test=p1_sccb_init
```

* 7 testcases passed, 110 `CHECK … PASS`, 0 `CHECK … FAIL`; sim time 1,000,560 ns; wall 10.62 s; exit code 0.
* `--seed 1` was also run: exit 0, `TEST_RESULT P1-01 PASS seed=1 cycles=1000560 wall_s=9.14 test=p1_sccb_init` (the default-seed output is the one kept in `run.log`).
* Full log: `hw/soc/sim/cocotb/p1_sccb_init/run.log`; results: `results_sccb_fast.xml`, `results_sccb_250k.xml`, `results_ov5640_init.xml`.

## Coverage vs SIM_PLAN P1-01 acceptance

| Acceptance item | Status | Where |
|---|---|---|
| START/STOP conditions, 7-bit address+W | PASS | `test_sccb_wr_protocol`: `txn1_start_condition`, `txn1_bytes_78_addrhi_addrlo_data` |
| ACK on 9th SCL high for every byte | PASS | `txn1_ack_all_four_bytes`, `txn1_open_drain_master_releases_sda_for_ack`, per-byte NACK `partial_nack_only_data_byte_nacked` |
| SCL frequency (TICK_DIV=100 → ~250 kHz) | PASS | `test_sccb_wr_250khz_default_divider`: period 4000 ns exact, 250.0 kHz; TICK_DIV=4 period checks |
| Open-drain direction (`oe=1` → line low, master never drives high; releases SDA for ACK) | PASS | `txn1_open_drain_oe_high_line_low`, `txn1_open_drain_master_releases_sda_for_ack`, `master_releases_sda_on_each_ack` |
| 254 table entries addr/data/order match `soc_ov5640_table` | PASS | `test_init_happy_path_254_entries`: `init_all_entries_addr_data_match_table`, `init_tx_count`, `init_254_start_conditions`, `last_entry_3821_00` |
| ACK path `done=1 error=0 cam_rst_n=1` | PASS | `test_init_happy_path_254_entries` |
| NACK → retry then fail (`error=1`), by RTL semantics | PASS | `test_init_nack_permanent_error`, `test_init_nack_retry_then_recover` |
| Watchdog timeout | PASS (tmr preload, see LIMITATION) | `test_init_watchdog_timeout` |
| Reset delay (accelerated parameters / count stages) | PASS (accelerated, see above) | `rst_low_phase_length_matches_param`, `reset_wait_phase_before_first_write`, gap checks |

## Notes / LIMITATION

* No RTL bug was found in these three modules; see findings in the P1-02/P1-03
  `BUG.md` for doc-vs-RTL notes.  NACK on `soc_sccb_wr` does not abort the
  remaining bytes of the current 4-byte transaction (all bytes are still sent,
  then `nack=1` at `done`); `soc_ov5640_init` retries the whole entry on
  `sccb_nack`.  That is the RTL behaviour and matches the old golden
  `tb_sccb.sv` / `tb_ov5640_init.sv`.
* Time acceleration: TICK_DIV=4 fast build, `US=1` + shortened reset/gap
  delays + RETRY_MAX=3 for init, and VPI preload of the watchdog counter for
  the 5.4 s watchdog.  The real default TICK_DIV=100 timing is separately
  measured (250 kHz) and no table entry is skipped.
* Self-contained local SCCB slave/checker; A1's `cocotb/lib/sccb_slave.py`
  (available later) was not adopted to avoid changing validated tests late.
