# BRAM Resource Analysis — Maximum Stereo Search Range per Device

This note answers two questions about porting the SGM 4-path engine:

1. With **one 18 Kb block RAM per disparity level**, what is the largest VESA
   resolution that still fits?
2. Given that arrangement, what is the **theoretical maximum disparity search
   range** on PG2L50H, PG2L100H, PG2L200H, XC7Z020 and XC7K325T, keeping block
   RAM utilisation at or below 90 %?

All numbers are derived from the storage model in section 1 and the vendor
device data in section 5. They are upper bounds that account for **block RAM
only** — logic, DSP and routing are not part of the budget.

> Historical note: this analysis was written for the original Verilog-2001
> prototype. The SystemVerilog core (`RTL/sgm_core.sv`) uses three independent
> row-buffer RAMs instead of one time-shared RAM, but the total row-buffer
> storage is unchanged: `3 paths × 2 banks × IMG_WIDTH × D × LR_WIDTH`. The
> one-plane-per-18Kb-block estimates below still apply as a storage model.

---

## 1. Storage model

### Cost word width

One disparity level needs one cost value per pixel:

| Quantity | Value | Width needed |
|---|---|---|
| Census vector | 24 bit → Hamming distance 0…24 | 5 bit |
| `SGM_INVALID_COST` (left-masked region) | 48 | 6 bit |
| `SGM_LR_WIDTH` (aggregated path cost, used by the RTL) | — | **6 bit** |

The two sources agree on a **6-bit logical cost word**. Everything below uses
`w = 6 bit`.

### Physical word width on block RAM

A block RAM cannot be addressed with an arbitrary port width. The native widths
are powers of two plus nine — 1, 2, 4, 9, 18 and, in simple-dual-port mode, 36
bits. On AMD 7-series the `RAMB18E1` port width attribute accepts exactly
`0, 1, 2, 4, 9, 18, 36, 72`, and Pango `DRM` is organised the same way (an 18 K
unit, splittable into two 9 K units).

A 6-bit word therefore has to be carried in the **9-bit mode**, which wastes
three bits per word but is the cheapest available mapping:

| Mode | Depth | Width | Bits used |
|---|---|---|---|
| 16K × 1 | 16384 | 1 | 16384 |
| 8K × 2 | 8192 | 2 | 16384 |
| 4K × 4 | 4096 | 4 | 16384 |
| **2K × 9** | **2048** | **9** | **18432** |
| 1K × 18 | 1024 | 18 | 18432 |

So one 18 Kb block can hold **at most 2048 words**, and the arithmetic optimum
is met exactly there: `2048 × 9 = 18,432 bit`, a full block.

### One level, one block RAM

```
N_max = 2048 pixels per row
```

That is the hard limit for the one-block-per-level arrangement. It is set by the
**depth** of the 9-bit mode, not by the bit budget.

> **Scope note.** This is the *theoretical* arrangement requested: one cost
> plane per disparity level, one word per pixel. The current RTL is more
> conservative — it keeps `Lr` vectors of all `D` levels per pixel, for three
> paths and two ping-pong row banks, i.e. `3 × 2 × W × D × 6` bit. For the
> reference configuration (640×480, `D = 32`) that is
> `3 × 2 × 640 × 32 × 6 = 737,280 bit`, exactly **40 × 18 Kb**. The numbers in
> section 3 are therefore optimistic for a direct copy of the existing
> architecture and are meant as the theoretical ceiling.

---

## 2. Largest VESA resolution for one level per block RAM

With `W ≤ 2048` columns, the standard VESA modes compare like this:

| VESA mode | Width | Bits per level (×9) | Blocks needed | Utilisation |
|---|---|---|---|---|
| 1280×720 | 1280 | 11,520 | 1 | 62.5 % |
| 1600×900 | 1600 | 14,400 | 1 | 78.1 % |
| 1920×1080 | 1920 | 17,280 | 1 | 93.8 % |
| 1920×1200 | 1920 | 17,280 | 1 | 93.8 % |
| **2048×1152** | **2048** | **18,432** | **1** | **100 %** |
| 2560×1440 | 2560 | 23,040 | 2 | 62.5 % |
| 2560×1600 | 2560 | 23,040 | 2 | 62.5 % |
| 3840×2160 | 3840 | 34,560 | 2 | 93.8 % |

Two boundaries matter:

- **2048 columns is the exact fit**: `2048 × 9 = 18,432 bits`, one complete
  block, and 2048 is also the depth limit of the 9-bit mode. Nothing is wasted.
- **2560 columns crosses the boundary.** The depth limit (2048) is exceeded
  first, so a level needs two cascaded blocks even though the bit count alone
  (`2560 × 6 = 15,360`) would suggest one. Utilisation halves to 62.5 %.

### Answer

The largest standard VESA resolution that keeps **all matching costs of one
disparity level inside a single 18 Kb block RAM** is

**2048×1152 (QWXGA)** — 2048 words of 9 bits, exactly 18,432 bits, **100 %** of
the block. 1920-wide modes (1920×1080, 1920×1200) also fit in a single block at
93.8 % and are the practical choice if a standard 16:9 or 16:10 panel is
required.

For a 640×480 frame, as shipped, one level occupies `640 × 9 = 5,760` bits —
31.3 % of a block RAM — which is why the reference configuration does not need
this optimisation.

---

## 3. Maximum search range per device

### Device block RAM resources

| Device | Vendor / family | Blocks (36 Kb) | Capacity | 18 Kb units `B` |
|---|---|---|---|---|
| PG2L50H | Pango Logos-2 | 85 | 3,060 Kb | 170 |
| PG2L100H | Pango Logos-2 | 155 | 5,580 Kb | 310 |
| PG2L200H | Pango Logos-2 | 415 | 14,940 Kb | 830 |
| XC7Z020 | AMD Zynq-7000 | 140 | 5,040 Kb | 280 |
| XC7K325T | AMD Kintex-7 | 445 | 16,020 Kb | 890 |

All five support an 18 Kb granularity directly: a Pango DRM block is
"one 36 K unit or two 18 K units", and an AMD `RAMB36E1` "can be divided into
two 18 K" memories. No device in this list forces whole 36 Kb allocations, so
`B` above is the usable block count.

### Formula

The number of 18 Kb blocks one disparity level needs at width `W` is

```
b_level = ceil(W / 2048)          (depth limit of the 9-bit mode)
```

and with a utilisation cap `u = 0.90` the maximum search range is

```
D_max = floor(u × B / b_level)
```

Because `MAX_MATCH_DEPTH_WIDTH` makes `D` a power of two in this RTL, the
usable value is the largest `2^k ≤ D_max`.

### At 2048×1152 — one block per level, 100 % of each block

`b_level = ceil(2048 / 2048) = 1`

| Device | `B` (18 Kb) | 90 % budget | `D_max` (raw) | `D` (2^k) | Range as % of width |
|---|---|---|---|---|---|
| PG2L50H | 170 | 153 | 153 | **128** | 6.25 % |
| PG2L100H | 310 | 279 | 279 | **256** | 12.5 % |
| PG2L200H | 830 | 747 | 747 | **512** | 25.0 % |
| XC7Z020 | 280 | 252 | 252 | **128** | 6.25 % |
| XC7K325T | 890 | 801 | 801 | **512** | 25.0 % |

### At 1920×1080 — also one block per level

`b_level = ceil(1920 / 2048) = 1`, so the search range is **identical** to the
2048×1152 table above. A narrower frame does not buy extra search range under a
per-level-per-block model; each level simply uses 93.8 % of its block instead of
100 %.

### At 2560×1440 and 3840×2160 — two blocks per level

`b_level = ceil(2560 / 2048) = 2` and `ceil(3840 / 2048) = 2`

| Device | `B` (18 Kb) | 90 % budget | `D_max` (raw) | `D` (2^k) |
|---|---|---|---|---|
| PG2L50H | 170 | 153 | 76 | **64** |
| PG2L100H | 310 | 279 | 139 | **128** |
| PG2L200H | 830 | 747 | 373 | **256** |
| XC7Z020 | 280 | 252 | 126 | **64** |
| XC7K325T | 890 | 801 | 400 | **256** |

### Reading the numbers

- Search range scales linearly with block RAM count, so the device ranking is
  XC7K325T (890) > PG2L200H (830) > PG2L100H (310) > XC7Z020 (280) > PG2L50H
  (170) — the two large parts are in the same class despite different vendors.
- 128 disparity levels at 2048×1152 (6.25 % of the width) is a usable range for
  1080p-class stereo; 512 levels (25 %) covers wide-baseline and close-range
  scenes.
- The XC7Z020 sits just below the 256 boundary (252 available against 256
  needed), so a `D = 256` build would need 256/280 = 91.4 % — one block over the
  90 % cap. Use `D = 128` there, or accept 91.4 %.

---

## 4. Assumptions and caveats

- **Block RAM only.** LUT, FF, DSP and routing are not counted; a real port must
  budget those separately.
- **Word-width quantisation.** The 6-bit cost word is carried in the 9-bit mode,
  so a level plane costs `W × 9` bits and is limited to 2048 words per block.
  Storing costs 6 bits deep in a 9-bit slot is a 33 % overhead that cannot be
  avoided on either vendor.
- **One word per (pixel, level).** The estimate assumes costs are consumed once
  per row. Architectures that double-buffer rows (ping-pong, as the current RTL
  does) or keep several paths resident multiply the footprint — with two banks
  the numbers above halve; with the three-path scheme (shared or three separate
  RAMs, as in the current SV core), six planes per level are live, so divide
  `D_max` by 6.
- **18 Kb splitting is available on all five parts.** Verified against the Pango
  Logos-2 DRM user guide and AMD WP377/UG473; no device here needs whole 36 Kb
  blocks, so the 18 Kb accounting above is valid.
- **90 % cap** applies to block RAM only, as requested.
- **`D` granularity.** The RTL parameter `MAX_MATCH_DEPTH_WIDTH` restricts `D`
  to powers of two, so the "raw" column is usually rounded down.

## 5. Device data sources

- Pango Logos-2 DRM User Guide — "Memory Capacity: one 36K unit or two 18K
  units", 18K/36K modes
  ([PDF](http://pangomicro.com/en/uploads/49630285_1729131726.pdf)).
- Pango Logos-2 device data sheet, `DS04001_Logos2 Family FPGA Device Data
  Sheet` — DRM block counts per device
  ([mirror](https://www.archive.org/download/pango-micro/DS04001_Logos2%20Family%20FPGA%20Device%20Data%20Sheet.pdf)).
- ALINX Logos-2 core-board tables — PG2L100H 155 × 36 Kb, PG2L200H 415 × 36 Kb
  ([PDF](https://www.alinx.com/public/upload/file/ALINX_PANGO.pdf)).
- AMD 7 Series FPGAs data sheet (DS180) — XC7Z020 140 × 36 Kb, XC7K325T
  445 × 36 Kb (= 16,020 Kb).
- AMD White Paper WP377, *7 Series FPGAs Embedded Memory Advantages* — a
  `RAMB36E1` can be divided into two 18 K memories
  ([PDF](http://www.xilinx.com/support/documentation/white_papers/wp377_7Series_Embed_Mem_Advantages.pdf)).
- AMD UG473, *7 Series FPGAs Memory Resources* — `RAMB18E1` configurations from
  16K×1 to 1K×18 and the legal port widths `0, 1, 2, 4, 9, 18, 36, 72`.
