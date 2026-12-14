# Formal verification demo — row-buffer address bounds

A small [SymbiYosys](https://github.com/YosysHQ/sby) demo for this project. It
does two things:

1. **Proves** that the shared row-buffer addresses of the historical
   Verilog-2001 `sgm_new_4` stay inside the on-chip RAM for every legal column
   value.
2. **Shows the old, broken address expression failing** with a concrete
   counterexample — the bug described in the historical *"Row-buffer address
   fix for non-power-of-two widths"* section, found by a tool instead of by
   simulation.

> The design has since been migrated to SystemVerilog (`RTL/sgm_core.sv`,
> `RTL/sgm_top.sv`). The new core uses three independent row-buffer RAMs with
> explicit `bank * IMG_WIDTH + col` addressing; the old `RTL/sgm_new_4.v` was
> removed from the working tree after the migration and remains in git history.
> This formal demo is kept as a record of the original bug and its fix.

## Files

| File | Purpose |
|---|---|
| `sgm_addr_bounds.sv` | Formal model of the address arithmetic, expressions copied from the historical `RTL/sgm_new_4.v` |
| `sgm_addr_bounds.sby` | SymbiYosys job: expects PASS |
| `sgm_legacy_addr.sv` | The old `{bank, col}` bit-concatenation address |
| `sgm_legacy_addr.sby` | SymbiYosys job: **expected to FAIL** — that is the demo |
| `run.sh` | Runs both and checks the expected outcomes |

## Requirements

- [SymbiYosys](https://github.com/YosysHQ/sby) (`sby`) and **yosys**
- A solver: `z3` (used here), `yices`, `boolector` or `bitwuzla`
- `python3`

How to install without root on Ubuntu (the way this demo was tested):

```bash
# sby is a Python script
git clone --depth 1 https://github.com/YosysHQ/sby ~/tools/sby

# z3: take the .deb from the Ubuntu archive and unpack it into your home
apt-get download z3 libz3-4          # writes .deb files, needs no root
for f in z3_*.deb libz3-4_*.deb; do dpkg-deb -x "$f" ~/tools/z3root; done
export PATH="$HOME/tools/z3root/usr/bin:$PATH"
export LD_LIBRARY_PATH="$HOME/tools/z3root/usr/lib/x86_64-linux-gnu:$LD_LIBRARY_PATH"
```

The [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build/releases)
bundles yosys, sby and the solvers in one download if you prefer a single
package. With sby on `PATH`, `sby -f ...` works as below; with the script
install, use `python3 ~/tools/sby/sbysrc/sby.py -f ...`.

## Run

```bash
cd formal
sby -f sgm_addr_bounds.sby     # DONE (PASS, rc=0)
sby -f sgm_legacy_addr.sby     # DONE (FAIL, rc=2)  <- expected
```

or `bash run.sh`, which runs both and fails if the expected outcomes change.

## What is proved

The model mirrors the address arithmetic of the historical `RTL/sgm_new_4.v`
(localparams at lines 429–434, column extension at 453–456, read/write
addresses at 561–587):

```
address = path_id * 2*IMG_WIDTH + bank * IMG_WIDTH + col
```

Assumptions (the invariant of the column counters):

```
0 <= stage4_col_d1 < IMG_WIDTH
0 <= stage4_col_d2 < IMG_WIDTH
```

Assertions (every enabled address is inside the shared RAM):

```
lr1_wr_addr, lr2_wr_addr, lr3_wr_addr < 3 * 2 * IMG_WIDTH
lr2_rd_addr                           < 3 * 2 * IMG_WIDTH
lr1_rd_addr                           < 3 * 2 * IMG_WIDTH   if col > 0
lr3_rd_addr                           < 3 * 2 * IMG_WIDTH   if col < IMG_WIDTH - 1
```

The last two are **conditional on purpose**: at `col = 0` the `col - 1` term
wraps to the top of the address space, and at `col = IMG_WIDTH - 1` the
`col + 1` term reaches `2 * IMG_WIDTH`. The RTL gates the corresponding read
enables (`lr1_rd_en`, `lr3_rd_en`) with exactly these column conditions, so the
conditional form is what the design relies on. An unconditional check would fail
on those wrap-around cases — try removing the `if` guards to see it.

## Result

```
sby -f sgm_addr_bounds.sby
  DONE (PASS, rc=0)      proof by k-induction

sby -f sgm_legacy_addr.sby
  DONE (FAIL, rc=2)      counterexample:
                         ram_row_bank = 1, stage4_col_d1 = 512
                         legacy_addr = 1536  >  OLD_DEPTH = 2*640 = 1280
```

The legacy expression `{ram_row_bank, stage4_col_d1}` computes
`bank * 2^COL_CNT_WIDTH + col` — for 640 columns that is `bank * 1024 + col`,
which reaches 1663 while the per-path depth is only `2 * 640 = 1280`. The fix in
the RTL adds `bank * IMG_WIDTH` explicitly instead of shifting the bank bit into
the address.

## Scope and next steps

- This verifies a **model of the address block**, not an instance of
  `sgm_new_4`: proving the whole module would mean constraining the streaming
  pipeline state (line buffers, FIFO handshake, delay chains). A cleaner next
  step is to extract the address arithmetic into a small combinational module
  that `sgm_new_4` instantiates and run the same proof on that module.
- Other properties worth trying:
  - WTA: the chosen disparity is the smallest-`d` index attaining the minimum
    aggregated cost;
  - frame shape: exactly `IMG_WIDTH * IMG_HEIGHT` `href`-valid outputs per frame;
  - boundary behaviour: the first row / first column vectors are all zero.
- For proving RTL changes equivalent (e.g. the Verilator-compatible register
  refactor), use `eqy` from the same SymbiYosys toolchain.
