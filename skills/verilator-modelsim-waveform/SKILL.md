---
name: verilator-modelsim-waveform
description: 在WSL Verilator仿真里抓取SoC链路短时间窗波形并用ModelSim WLF View查看（GTKWave在WSLg下空白）；含单入口 bash 脚本 wave_gui.sh 用法、关键信号、FST→VCD清洗→vcd2wlf→vsim流程、实测耗时与清理。
---

# Verilator + ModelSim 波形查看（SoC Link Bench）

## 何时使用
需要看 `soc_top` 链路（DVP → cam_dma → AXI → disp_fetch → disp_out → TMDS）某短窗口内部信号时。常规链路回归用 soclink MCP（`skills/soclink-mcp-verification/SKILL.md`），不要为回归临时开 GUI。

## 关键事实（2026-12-23 实测）
- **Verilator 5.020 没有内置波形 GUI**；`--trace-fst` 生成 FST（脚本写到 `/dev/shm`，内存 tmpfs，不落盘）。
- **WSLg 下 GTKWave 3.3.116（GTK3）打开是纯白空窗口**：即使极小 FST 也空白；FST 已正确载入（1557 signals），是 GUI 渲染问题；`GDK_BACKEND=x11` 也不能修复 → 已弃用。改用 **Windows 原生 ModelSim SE-64 2020.4 的 WLF View**（`C:\modeltech64_2020.4\win64\{vcd2wlf,vsim}.exe`）。
- 一键入口：`hw/soc/sim/link/bench/wave_gui.sh`（**单入口 bash 脚本，本机 WSL Ubuntu bash**；取代原 PowerShell 包装）：同一脚本完成 WSL Verilator 抓取、FST→VCD 清洗，并通过 WSL Windows interop 调 `vcd2wlf.exe` / `vsim.exe` 打开 ModelSim WLF View。RTL 只被读取/编译，`-DWAVE_TRACE`、`--trace-fst` 只在临时 trace 构建上生效；**不改 RTL、不留永久波形**。波形视图信号表在同目录 `wave.do.tpl`。

## 用法（本机 bash）
PowerShell 里的 `bash` 就是 WSL Ubuntu bash，路径要用 `/mnt/e/...` Linux 路径：
```bash
bash "/mnt/e/FPGA OBJ/SGM_4_PATH - dsh/Pango_version_project/sgm_4_path_dsh/hw/soc/sim/link/bench/wave_gui.sh"
# 可选：--mode boot | --start-ns N | --end-ns N | --no-build | --keep | --capture-only
bash "/mnt/e/FPGA OBJ/SGM_4_PATH - dsh/Pango_version_project/sgm_4_path_dsh/hw/soc/sim/link/bench/wave_gui.sh" --mode boot --start-ns 0 --end-ns 1000000
bash "/mnt/e/FPGA OBJ/SGM_4_PATH - dsh/Pango_version_project/sgm_4_path_dsh/hw/soc/sim/link/bench/wave_gui.sh" --no-build --keep
```
| 选项 | 默认 | 含义 |
|---|---|---|
| `--mode e2e`（默认）/ `boot` | e2e | e2e：默认 trace 窗口 **17.65–17.95 ms（300 µs，显示第 1 帧 RAW 有效区起始）**；boot：默认 **0–1 ms** |
| `--start-ns N` / `--end-ns N` | 见上 | 绝对仿真时间（ns）；`--end-ns 0` = 自然结束（不传 `+WAVE_END_NS`） |
| `--no-build` | 关 | 复用 `/root/sgm_sim/link/wave_build/obj/Vtb_soc_link`（带 trace 的临时构建） |
| `--keep` | 关 | ModelSim 退出后保留 `%TEMP%\soclink_wave.XXXXXX` 下的 WLF/do |
| `--capture-only` | 关 | 只完成 WSL 抓取并保留清洗后的 VCD，不调 vcd2wlf/vsim（无 GUI 调试用） |

> 本机 WSL 的 `WSLInterop` binfmt 条目可能因 systemd-boot 丢失；`wave_gui.sh`（及历史 PDS `.sh` 脚本）在条目缺失且 `/proc/sys/fs/binfmt_misc/register` 可写时会恢复 `:WSLInterop:M::MZ::/init:PF`，从而能直接从 WSL bash 调 `vcd2wlf.exe`/`vsim.exe`/`pds_shell.exe`。若仍失败，先检查 `/proc/sys/fs/binfmt_misc/WSLInterop`。

e2e 模式运行参数：`+E2E +NPAIRS=1 +EARLY_STOP +NO_DUMP +JOB_DIR=/root/sgm_sim/link/wave_job +MEM_LAT_HEX=... +WAVE_FILE=... +WAVE_START_NS=... +WAVE_END_NS=...`；先找 `artifacts/jobs/*` 中最近一个含 `frames_left.hex`、`frames_right.hex`、`golden_crc.hex` 的 job 拷到 `/root/sgm_sim/link/wave_job`（**没有就先跑一次 `e2e_raw_3pairs`**）。boot 模式不传 E2E 参数。

## 内部流水线（排错用）
1. **WSL 构建/仿真**（`wave_gui.sh`）：Verilator `--binary --timing --trace-fst --trace-depth 5 -DWAVE_TRACE` 编译到 `/root/sgm_sim/link/wave_build/obj`（可删的临时目录；日志 `wave_build/build.log`、`wave_run.log`）。`tb_soc_link.sv` 的 `ifdef WAVE_TRACE` 块：`+WAVE_FILE=`、`+WAVE_START_NS=`（延迟后 `$dumpfile` + `$dumpvars(0, tb_soc_link)`）、`+WAVE_END_NS=`（到点 `$display("SOCLINK_WAVE_END ...")` 后 `$finish`）。FST 写 `/dev/shm/soclink_wave_<pid>.fst`。
2. **FST → VCD 清洗**（`wave_gui.sh`）：`fst2vcd "$OUT" | sed -E 's/^\$var [A-Za-z_]+ /$var wire /' | grep -v 'UART_BIT_NS' | grep -v '^r' > .../wave_build/soclink_wave.vcd`。原因：ModelSim 2020.4 的 `vcd2wlf` 只认 `wire/reg`（fst2vcd 会输出 logic/int/longint/parameter/real_parameter）；`UART_BIT_NS` 是 real 参数，会产生非法 `r...` 数值行 → 同时丢弃该变量与所有 `r` 行。
3. **VCD → WLF**（Windows）：`vcd2wlf.exe \\wsl.localhost\Ubuntu\root\sgm_sim\link\wave_build\soclink_wave.vcd %TEMP%\soclink_wave\wave.wlf`；随后立即删除 WSL 中间 VCD。
4. **打开 Wave**：以 `%TEMP%\soclink_wave` 为工作目录启动 `vsim.exe -view wave.wlf -do wave.do`，**用相对路径** `wave.wlf`/`wave.do`（参数里带空格的路径会弄坏 vsim 调用）。`wave.do` 预置约 60 个带标签的信号、按 8 组分隔，并 `wave zoom range <start_us>us <end_us>us` 到窗口范围。
5. **关闭与清理**：ModelSim 里 File → Exit；`vsim.exe` 退出后脚本自动删 `%TEMP%\soclink_wave.XXXXXX` 下的 WLF/do（除非 `--keep`）。WSL 的 FST 由 trap 删除、VCD 在 vcd2wlf 后删除；`/root/sgm_sim/link/wave_build` 保留 trace 二进制/日志，可随时 `rm -rf`。

注意：脚本会一直阻塞到 ModelSim 退出；agent 自动化时放后台 job 或确认能交互关闭。它另起一个 `vsim.exe -view` 进程；若已有打开的 ModelSim 会话/未保存波形，先保存并关闭（或确认互不干扰）再运行，避免文件/工作目录冲突。

## 预置信号与观测提示（以 `bench/wave.do.tpl` 生成到 `%TEMP%\soclink_wave.*\wave.do` 的内容为准）
- **时钟 / DVP1**：`tb.cmr_1_pclk/vref/href/din`、`dut.aclk125`、`dut.pix_clk148m5`。
- **DVP capture** `dut.u_cam1_dvp`：`capturing`、`line_cnt`、`pix_cnt`、`wpush`。
- **CAM1 DMA** `dut.u_cam1_dma`：`st`、`bcnt`、`beat_idx`、`wvalid_r`、`m_axi_awvalid/awready/wvalid/wready/bvalid/bready`。
- **AXI interconnect** `dut.ic_*`：`awvalid/awready/wvalid/wready/arvalid/arready/rvalid/rready/rlast`。
- **frame_mgr** `dut.u_frame_mgr`：`disp_acq`、`latest1_valid`、`latest1`、`hold_valid_l`、`hold_slot_l`、`dhold_vl`、`dhold_l`。
- **display fetch** `dut.u_disp_fetch`：`fst`、`target`、`cur_line`、`prepared_line`、`m_axi_arvalid/arready/rvalid/rready`、`ready_tog`、`we_l`、`wbank`。
- **display out** `dut.u_disp_out`：`de_q`、`vs_q`、`hs_q`、`xpos`、`ypos`、`vcnt`、`disp_en_l`、`avail_l`、`in_l`、`rsel`、`pix565`。
- **TMDS** `dut.u_disp_out.u_rgb2tmds`：`pdataoutraw[0..2]` = `tmds_encoder` 输出的 **10-bit 编码符号**（TB 的 TMDS sink 抓取/解码点）；`pdataout[0..2]` = 送入编码器的 **8-bit 并行字节**（`vid_pdata` 的 3 个通道），不是串行引脚。

**典型判断**：
- DVP：`vref` 高包络约 480 行，每行 `href` 高 640 像素（每像素 2 个 `pclk`，先高字节后低字节）；`capturing` 保持高；`pix_cnt` 0→639、`line_cnt` 0→479 循环，`wpush` 周期性脉冲。
- cam_dma（v0.14-LINK prefill）：`st` 先进 `D_FILL`，`bcnt` 从 0 涨到 8 后才发 `m_axi_awvalid`；之后 AW 握手、`beat_idx` 0→7 从 `bbuf` 发 W beat。若 AW 在数据未备齐时就发出并长期占住 `ic_awvalid`，`ic_arready` 不下来 → `disp_fetch` 的 AR 被阻塞 → 显示缺行/黑行（M1 修复的根因现象）。
- fetch：`target`/`prepared_line` 逐行推进；`ready_tog` 每帧约 960 次翻转（480 行 × 2 个 RAW 区域）；`m_axi_arvalid/arready` 成组握手；`we_l`/`wbank` 指示行缓冲写入。`ready_tog` 远少于 960 / `arvalid` 长期不握手 = 取数被饿死。
- disp_out：有效区 `de_q=1`，`xpos` 0→1919、`ypos`/`vcnt` 逐行递增；RAW 区 `pix565` 逐像素变化；`disp_en_l/avail_l/in_l/rsel` 反映行缓冲读出、hold 槽选择；消隐/非 RAW 区应为黑。
- frame_mgr：帧边界附近 `disp_acq` 脉冲；`latest1_valid/latest1`、`hold_valid_l/hold_slot_l` 切换到下一帧的保持槽；`dhold_*` 是延迟同步版本。
- TMDS：`de_q` 有效期间 `pdataoutraw[0..2]` 应为合法 10-bit 符号（如失配先查像素/时序，不要先怀疑 OSERDES 桩）。

## 实测证据与耗时
- boot（0–1 ms）：FST ≈ **1.6 MB**；e2e 默认窗口（300 µs）：FST ≈ **3.2 MB** → VCD ≈ **49 MB** → WLF ≈ **9.7 MB**；带 trace 的仿真约 **1–2 分钟** wall，`vcd2wlf` ≈ **8 s**，ModelSim 打开 Wave 后可见分组/缩放好的信号。首次还要加 WSL Verilator 构建时间（`--no-build` 可跳过）。
- 证据来源：`hw/soc/sim/link/README.md` 的 “临时波形观测” 小节、`bench/wave_gui.sh` / `bench/wave.do.tpl`、`bench/tb_soc_link.sv` 的 `WAVE_TRACE` 块与 `M1_RAW_E2E_REPORT.md`。

## 限制
- 只覆盖 `tb_soc_link` 层次（trace-depth 5）；层级/信号改名后 `add wave` 失败的项会被 `SKIP` 跳过，需按当前 RTL/TB 更新 `wave.do`（脚本每次重新生成）。
- OSERDES 是行为桩、TMDS 只到 10-bit 符号级；pin 级串行/真实 DDR3 时序不在此波形范围。
- FST/VCD/WLF 都是临时产物，不作交付证据；需要保留时用 `--keep` 并自行拷贝/改名。`/root/sgm_sim/link/wave_build` 可删，重建即可。
