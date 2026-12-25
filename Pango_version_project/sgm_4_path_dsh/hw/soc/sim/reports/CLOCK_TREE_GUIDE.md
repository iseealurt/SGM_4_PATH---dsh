# soc_top 时钟树说明与后续时钟域接入指南（v0.15-CLK）

日期：2026-12-23；器件：PG2L200H-6-FBB676；PDS 2025.2；基线报告：`build/soc_top/report_timing_v0p15_clk4.rtr`（`Design Summary : All Constraints Met.`）。

## 1. PLL / 时钟硬核占用（v0.15-CLK4 PnR 最终资源表）

| 硬核 | 已用 / 总数 | 说明 |
|---|---:|---|
| **GPLL**（通用） | **4 / 10**（40%） | 剩余 **6 个** |
| PPLL | 2 / 10（20%） | DDR3 PHY 的 DQS bank 0/1 专用，不应挪作通用 |
| HSSTLP_PLL | 0 / 4 | HSSTL 收发器专用 |
| HSSTLP lane | 0 / 8 | — |

已用 4 个 GPLL：
- `u_pll_disp` @ GPLL_7_1381：27 MHz `free_clk` → CLKOUT0 148.5 MHz（像素）/ CLKOUT1 742.5 MHz（TMDS 串行 5×）。
- `u_pll_sys` @ GPLL_727_769：125 MHz `ref_clk125` → CLKOUT0 100 MHz `soc_aclk100` / CLKOUT1 62.5 MHz `soc_sgm_clk`。
- DDR3 PHY：`ddrphy_gpll` @ GPLL_727_1075、`rst_clk_gpll` @ GPLL_727_463（DDR3 IP 内部，约 2 个）。

## 2. 时钟域一览（FDC：`hw/soc/constraints/soc_top_pg2l200h.fdc`）

| 时钟 | 来源 | 频率 | 主要负载 | 备注 / 异步组 |
|---|---|---:|---|---|
| `free_clk` | 板级 27 MHz 输入 (D18) | 27 MHz | `u_pll_disp`、`u_pll_sys`?（`soc_pll_sys` 用 `ref_clk125`；`free_clk` 只给 `u_pll_disp`） | 声明时钟 |
| `soc_pix_clk148m5` | `u_pll_disp` CLKOUT0 | 148.5 MHz | 显示像素域（timing/encoder/linebuf 读等 158 个时钟引脚） | 与 `soc_tmds_clk742m5` 同组 `soc_async_display`，对 125/100/62.5 异步 |
| `soc_tmds_clk742m5` | `u_pll_disp` CLKOUT1 | 742.5 MHz | 8 个 OSERDES 的 SERCLK/OCLK（16 pin） | 同上 |
| `soc_aclk100` | `u_pll_sys` CLKOUT0 | 100 MHz | SGM 相关逻辑 | `soc_async_125_100_62` 组 |
| `soc_sgm_clk` | `u_pll_sys` CLKOUT1 | 62.5 MHz | SGM 数据通路 | 同上 |
| `ddrphy_sysclk`、`rst_clk`、`phy_dq_clk_*`/`phy_dq_sysclk_*` | DDR3 PHY 内部 PLL/PPLL | 125/500/... | DDR3 控制器/PHY | 由 IP 自带；DDR PHY 内部另有 skew/多周期约束 |
| `cam1_pclk`、`cam2_pclk` | 外部 OV5640 PCLK 输入 | 约束 71.43 MHz（14 ns） | DVP capture | 互相异步、对系统异步；`soc_async_cam` |
| `ref_clk`/`rst_clk` 等 | `ref_clk_p` 125 MHz 输入 | 125 MHz | DDR PHY、系统 125 MHz | 见 FDC |

跨域约定：同 PLL 的 `soc_pix_clk148m5`/`soc_tmds_clk742m5` 保持同步关系（不设 async）；不同 PLL/外设时钟之间在 FDC 里用 `set_clock_groups -asynchronous` 分组；数据跨域一律异步 FIFO / toggle 2FF 握手（`soc_async_fifo`、`disp_ready_tog`、事件同步等），不要跨异步组直接做逻辑。

## 3. 显示时钟树（v0.15-CLK4，OSERDES skew 已收敛）

```
u_pll_disp (GPLL @ GPLL_7_1381)
 ├─ CLKOUT0 148.5 MHz ── pix_clk148m5 ──┬─ 主像素树（PDS 自动缓冲 pix_clk148m5_rt_0_clkbufg，
 │                                       │    158 loads：soc_display_out/timing/encoder、linebuf 读等）
 │                                       └─ OCLKDIV deskew 支路：
 │                                            u_disp_oclk_buf      (GTP_CLKBUFG)
 │                                          → u_disp_oclk_buf_dly  (GTP_CLKBUFG)
 │                                          → u_disp_oclk_buf_dly2 (GTP_CLKBUFG)
 │                                          → disp_oclk148m5 (fanout 8)
 │                                          → 8 × OSERDES OCLKDIV pin（4 lane × 2 OSERDES）
 └─ CLKOUT1 742.5 MHz ── tmds_clk742m5 ── clkbufg_39 (PDS 自动 GTP_CLKBUFG)
                                        → ntclkbufg_4 (fanout 16 = 8×SERCLK + 8×OCLK)
                                        → 8 × OSERDES SERCLK / OCLK pin
```

- 为什么是 3 个串联 `GTP_CLKBUFG`：PDS 的 **Skew Summary** 是对器件单元时钟端口（这里为 OSERDES `OCLKDIV`↔`SERCLK`）的插入延迟差检查，`Slack = Required − Actual`；本器件要求 Slow ≤0.280 ns / Fast ≤0.163 ns（反方向为 Slow ≤1.186 / Fast ≤1.377 ns）。原设计 SERCLK 支路（742.5 MHz，PLL CLKOUT1→缓冲→fanout16）比 OCLKDIV 支路（148.5 MHz CLKOUT0→单缓冲→fanout8）晚 0.554 ns（slow）/0.361 ns（fast）。PDS 对各时钟域分别做时钟树平衡，不会自动对齐这对跨频率的 OSERDES 引脚；在 OCLKDIV 支路串入 **3 级 GTP_CLKBUFG** 后补偿了时钟树延迟差。
- 迭代记录（详见 M1 报告 §7）：
  - 基线：actual 0.554/0.361 → slack −0.274/−0.198（VIOLATED）。
  - 尝试 A：把 742.5 MHz 串行时钟拆成 2 个并行 `GTP_CLKBUFG`（每个 fanout8）——skew 不变（布线/缓冲延迟未变）；且引入 DDR setup −0.005 ns，已回退。
  - 尝试 B：`u_pll_disp` 的 `STATIC_PHASE0=2`（+0.337 ns CLKOUT0 相移），并同步更新 FDC `edge_shift` —— 常规 setup 路径的时钟边沿确实变化（0.336/3.703 ns），但 PDS 的 Skew Summary 只看时钟插入延迟（路径从 0.000 起算），报 same 0.554/0.361；说明 **PLL 静态相移不能用来满足 Skew Summary**，已回退 PLL/FDC（`.v`/`.idf`/FDC 均恢复原值）。
  - 尝试 C：OCLKDIV 支路串 2 级 `GTP_CLKBUFG` → actual 0.301/0.211，slack −0.021/−0.048（仍差一点）。
  - 最终：OCLKDIV 支路串 **3 级** `GTP_CLKBUFG` → 正向 actual **0.048**（slow，req 0.280，slack +0.232）/ **0.061**（fast，req 0.163，slack +0.102）；反向 actual 1.049（slack +0.137）/ 0.654（slack +0.723）；**Skew Summary 0 failing**。
- **结论/注意**：当前方案是通过固定插入延迟匹配 PDS 的 Skew Summary 要求；它依赖 PDS 的布局布线结果（若日后改 RTL/换器件/大改布局，必须重新检查 Skew Summary）。从真实硬件角度这是时钟树 deskew 缓冲；厂商参考设计同项检查的过约束程度仍需上板验证（见 M1 报告 §6.1）。

## 4. 后续新增时钟域检查清单

1. **PLL 预算**：还有 6 个 GPLL 可用；PPLL/HSSTLP_PLL 属专用资源不要占。新增 PLL 用 `hw/soc/ip/soc_pll_*` 的生成方式（`.v` 与 `.idf` 同步修改；如加静态相位/分频需同时更新 FDC generated clock 与仿真模型 `hw/soc/sim/link/bench/hwsim/soc_pll_sim.sv`）。
2. **FDC**：新输入时钟 `create_clock`；PLL 输出按 PDS synthesis inference 的 `edge_shift` 写 `create_generated_clock`。**不要指望 PLL STATIC_PHASE0 改变 Skew Summary**（PDS 该检查只看插入延迟；静态相移只在普通 setup/hold 路径的边沿时间生效）。
3. **时钟缓冲（关键）**：高频/高 fanout 时钟在 RTL 显式例化 `GTP_CLKBUFG`（参考本文件 §3 与 `soc_top.sv` 的 `u_disp_oclk_buf*`）；互相关联的时钟支路使用同类型缓冲并关注各自 fanout；若 PDS `Skew Summary` 报 `OCLKDIV↔SERCLK` 或类似 pin-to-pin skew，**物理上**在较早的支路串/并 `GTP_CLKBUFG` 调延迟，然后重跑 PnR 看 Skew Summary；不要用 `set_clock_latency` 去“改报告”（它只改分析关系，不改变真实延迟；此前 FDC 已记录过该方案被否决）。
4. **异步分组**：无关时钟加入 `set_clock_groups -asynchronous`；同 PLL 有关联的时钟不要放进 async；跨域统一异步 FIFO/toggle 2FF。
5. **签核检查**：每轮 PnR 看 `report_timing_v*.rtr` 的 `Design Summary`、Setup/Hold/Recovery/Removal/MPW 各 Summary 的 failing endpoints 必须为 0、Skew Summary 也须 0 failing；看 PnR log 资源表 GPLL/PPLL/HSSTLP；更新报告与位流 SHA。
6. **仿真回归**：改时钟/缓冲后跑 `make p1-dir DIR=p1_display`、`python -m soclink.cli run boot_check/e2e_raw_3pairs`；若新增器件原语，补 `hw/soc/sim/cam_tb/stub_serdes.v` 与 `hw/soc/sim/link/bench/hwsim/gtp_prims_sim.sv`。

## 5. 本轮涉及文件

- `hw/soc/rtl/soc_top.sv`：OCLKDIV 支路 3 级 `GTP_CLKBUFG`（`u_disp_oclk_buf` → `u_disp_oclk_buf_dly` → `u_disp_oclk_buf_dly2`）。
- `hw/soc/sim/reports/M1_RAW_E2E_REPORT.md` §7：时钟树优化迭代与最终时序结果。
- 时序/位流：`hw/soc/build/soc_top/report_timing_v0p15_clk4.rtr`、`soc_top_v0p15_clk4.sbit`、`pds2025_pnr_v0p15_clk4.log`。
- PDS 流程脚本：`hw/soc/sim/link/artifacts/run_pds_v0p15_clk*.sh`（CLK1..CLK4，WSL bash 单入口，经 Windows interop 调 `pds_shell.exe`）；退出码记录 `pds_v0p15_clk*.exit.txt`。
