# BRAM Resource Analysis — Maximum Stereo Search Range per Device

This note answers two questions about porting the SGM 4-path engine:

1. With **one 18 Kb block RAM per disparity level**, what is the largest VESA
   resolution that still fits?
2. Given that arrangement, what is the **theoretical maximum disparity search
   range** on PG2L50H, PG2L100H, PG2L200H, XC7Z020 and XC7K325T, keeping block
   RAM utilisation at or below 90 %?

All numbers are derived from the storage model in section 1 and the vendor
device data in section 4. They are upper bounds that account for **block RAM
only** — logic, DSP and routing are not part of the budget.

---

## 1. Storage model

### Cost word width

One disparity level needs one cost value per pixel:

| Quantity | Value | Width needed |
|---|---|---|
| Census vector | 24 bit → Hamming distance 0…24 | 5 bit |
| `SGM_INVALID_COST` (left-masked region) | 48 | 6 bit |
| `SGM_LR_WIDTH` (aggregated path cost, used by the RTL) | — | **6 bit** |

The two sources agree on a **6-bit cost word**. Everything below uses
`w = 6 bit`.

### One level, one block RAM

A 18 Kb block RAM holds 18,432 bits, so a plane holding one disparity level for
a full image row stores

```
N_max = 18,432 bit / 6 bit = 3,072 pixels per row
```

That is the hard limit for the one-BRAM-per-level arrangement.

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

With `W ≤ 3,072` columns, the standard VESA modes compare like this:

| VESA mode | Width | Bits per level | Block RAMs needed | Utilisation of each |
|---|---|---|---|---|
| 1280×720 | 1280 | 7,680 | 1 | 41.7 % |
| 1600×900 | 1600 | 9,600 | 1 | 52.1 % |
| 1920×1080 | 1920 | 11,520 | 1 | 62.5 % |
| 1920×1200 | 1920 | 11,520 | 1 | 62.5 % |
| 2048×1152 | 2048 | 12,288 | 1 | 66.7 % |
| **2560×1440** | **2560** | **15,360** | **1** | **83.3 %** |
| **2560×1600** | **2560** | **15,360** | **1** | **83.3 %** |
| 3840×2160 | 3840 | 23,040 | 2 | 62.5 % |

Two boundaries matter:

- **3,072 columns is the exact fit** (100 % of one block RAM). No standard VESA
  mode has that width — it is the arithmetic optimum, not a usable video mode.
- **3,840 columns crosses the boundary**: one level no longer fits in one block
  RAM, so the "one level, one block RAM" condition is violated and the per-block
  efficiency drops back to 62.5 %.

### Answer

The largest standard VESA resolution that keeps **all matching costs of one
disparity level inside a single 18 Kb block RAM** is

**2560×1440 (WQHD), equivalently 2560×1600 (WQXGA)**, using 15,360 of 18,432
bits — **83.3 %** of the block, the best efficiency available among standard
modes. 1920-wide modes also fit but waste a third of the block.

For a 640×480 frame, as shipped, one level occupies only 3,840 bits — 20.8 % of
a block RAM — which is why the reference configuration does not need this
optimisation.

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

Both vendors allow an 18 Kb granularity directly: Pango DRM blocks are
configurable as "two 18 K or one 36 K", and AMD 7-series provides RAMB18 as well
as RAMB36.

### Formula

The number of block RAMs one disparity level needs at width `W` is

```
b_level = ceil(W × 6 / 18,432)
```

and with a utilisation cap `u = 0.90` the maximum search range is

```
D_max = floor(u × B / b_level)
```

Because `MAX_MATCH_DEPTH_WIDTH` makes `D` a power of two in this RTL, the
usable value is the largest `2^k ≤ D_max`.

### At 2560×1440 — one block RAM per level

`b_level = ceil(2560 × 6 / 18,432) = ceil(0.833) = 1`

| Device | `B` (18 Kb) | 90 % budget | `D_max` (raw) | `D` (2^k) | Range as % of width |
|---|---|---|---|---|---|
| PG2L50H | 170 | 153 | 153 | **128** | 5.0 % |
| PG2L100H | 310 | 279 | 279 | **256** | 10.0 % |
| PG2L200H | 830 | 747 | 747 | **512** | 20.0 % |
| XC7Z020 | 280 | 252 | 252 | **128** | 5.0 % |
| XC7K325T | 890 | 801 | 801 | **512** | 20.0 % |

### At 1920×1080 — also one block RAM per level

`b_level = ceil(1920 × 6 / 18,432) = ceil(0.625) = 1`, so the search range is
**identical** to the 2560×1440 table above. A narrower frame does not buy extra
search range under a per-level-per-block model; it only wastes block RAM.

### At 3840×2160 — two block RAMs per level

`b_level = ceil(3840 × 6 / 18,432) = ceil(1.25) = 2`

| Device | `B` (18 Kb) | 90 % budget | `D_max` (raw) | `D` (2^k) |
|---|---|---|---|---|
| PG2L50H | 170 | 153 | 76 | **64** |
| PG2L100H | 310 | 279 | 139 | **128** |
| PG2L200H | 830 | 747 | 373 | **256** |
| XC7Z020 | 280 | 252 | 126 | **64** |
| XC7K325T | 890 | 801 | 400 | **256** |

### Reading the numbers

- Search range scales linearly with block RAM count, so the device ranking is
  PG2L200H (830) > XC7K325T (890) > PG2L100H (310) > XC7Z020 (280) > PG2L50H
  (170) — the two large parts are in the same class despite different vendors.
- 128 disparity levels at 2560×1440 (5 % of the width) is already the standard
  usable range for 1080p-class stereo; 512 levels (20 %) covers wide-baseline
  and close-range scenes.
- The XC7Z020 sits just below the 256 boundary (252 of the required 256), so a
  `D = 256` build needs 256/280 = 91.4 % — one block RAM over the 90 % cap. Use
  `D = 128` there, or accept 91.4 %.

---

## 4. Assumptions and caveats

- **Block RAM only.** LUT, FF, DSP and routing are not counted; a real port must
  budget those separately.
- **One word per (pixel, level).** The estimate assumes costs are consumed once
  per row. Architectures that double-buffer rows (ping-pong, as the current RTL
  does) or keep several paths resident multiply the footprint — with two banks
  the numbers above halve; with the current three-path shared scheme, six planes
  per level are live, so divide `D_max` by 6.
- **18 Kb granularity.** If a build forces 36 Kb blocks, the small parts lose
  efficiency at odd widths; the figures above assume 18 Kb blocks are available.
- **90 % cap** applies to block RAM only, as requested.
- **`D` granularity.** The RTL parameter `MAX_MATCH_DEPTH_WIDTH` restricts `D`
  to powers of two, so the "raw" column is usually rounded down.

## 5. Device data sources

- Pango Logos-2 device data sheet, `DS04001_Logos2 Family FPGA Device Data
  Sheet` — DRM block counts per device
  ([mirror](https://www.archive.org/download/pango-micro/DS04001_Logos2%20Family%20FPGA%20Device%20Data%20Sheet.pdf)).
- ALINX Logos-2 core-board tables — PG2L100H 155 × 36 Kb, PG2L200H 415 × 36 Kb
  ([PDF](https://www.alinx.com/public/upload/file/ALINX_PANGO.pdf)).
- AMD 7 Series FPGAs data sheet (DS180) — XC7Z020 140 × 36 Kb, XC7K325T
  445 × 36 Kb (= 16,020 Kb).
