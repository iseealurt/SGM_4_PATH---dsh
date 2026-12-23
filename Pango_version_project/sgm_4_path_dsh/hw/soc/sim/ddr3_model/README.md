# Micron DDR3 behavioral model (from the generated HMIC_S v1.16a example design)

Source (unmodified vendor files):
- `ipcore/ddr3_std/example_design/bench/mem/ddr3.v`  (Micron DDR3 model v1.73, "BUS Functional", 171 KB)
- `ipcore/ddr3_std/example_design/bench/mem/ddr3_parameters.vh` (timing + size parameters, 4Gb DDR3 datasheet based)
- Vendor demo testbench: `ipcore/ddr3_std/example_design/bench/ddr3_tb/ddr3_test_top_tb.v` (+ `_uvs` variant)
- Vendor sim scripts: `ipcore/ddr3_std/sim/{modelsim,vcs,uvs}/` (ModelSim/VCS; file lists use old absolute paths)

Defines required when compiling the model (same as vendor `sim_file_list.f`):
`-Dden4096Mb -Dx16` (board part is MT41K256M16xx, 4Gb x16, 2 devices = x32 bus; 1000 Mbps).

## Icarus Verilog patch
`ddr3.v` here is the vendor file with only 5 legacy task declarations fixed:
`input i; reg [4:0] i;` -> `input [4:0] i;` (tasks cmd_addr_timing_check, dqs_pos/neg_timing_check,
... 5 places; Icarus rejects scalar port + vectored reg redeclaration). After this it compiles with
`iverilog -g2012 -I . -Dden4096Mb -Dx16 mem/ddr3.v` (the vendor file uses a relative
include `../../example_design/bench/mem/ddr3_parameters.vh`, so keep/copy the directory layout
`example_design/bench/mem/` when compiling, or add `-I` and a matching cwd).

Not yet used by any testbench in this project; the vendor `ddr3_test_top_tb.v` needs ModelSim/VCS
(Pango GTP primitive simulation library from the PDS install).
