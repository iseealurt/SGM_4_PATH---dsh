# Third-party open-source RTL

## verilog-axi

- Upstream: https://github.com/alexforencich/verilog-axi
- License: MIT (`verilog-axi/COPYING`)
- Pinned commit: `516bd5dadc3365b7f9e225d2af8fe0b8d804fe53` (2025-02-27, master)
- Local vendored path: `third_party/verilog-axi` (cloned `--depth 1`, original README/license/test/syn files kept).

This library supplies parameterized AXI4/AXI4-Lite building blocks instead of writing a custom bus fabric from scratch. Planned use in the PG2L200H SoC integration:

- `axi_interconnect` / `axi_crossbar`: multi-master arbitration to the Standard AXI4 HMIC_S DDR3 slave and address regions;
- `axi_adapter`: data-width conversion where needed;
- `axi_register`: timing isolation on long AXI routes;
- `axi_dma` / `axi_cdma` (as applicable): block-transfer data movers behind custom format pack/unpack and frame-control logic.

Status: vendored for integration. A PDS 2025.2 compile probe (`hw/axi_lib_probe/build`, top `axi_interconnect`) analyzed the full `rtl/*.v` library and completed `Process "Compile" done.` with 0 errors. **Important Pango compatibility setting:** the upstream `.v` files use `$error` inside generate checks, so ADS requires SystemVerilog mode even though files end in `.v`:

```tcl
set_option -options { top_module {axi_interconnect} verilog_standard {SystemVerilog}} [get_filesets design_1]
```

Without that option PDS reports `Verilog-4304 $error is not supported for Verilog`. The compile probe is compile-only (no synthesis/PnR and not yet integrated into the SoC top). Upstream README marks the repository deprecated in favor of https://github.com/fpganinja/taxi, so the pinned MIT snapshot is used as a known public baseline; any fixes needed for Pango synthesis/timing must be recorded locally.

No files in this directory have been modified. Nothing in the project's earlier reference documents is relicensed by adding this directory.
