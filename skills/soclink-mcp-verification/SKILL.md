---
name: soclink-mcp-verification
description: 使用已安装的soclink SoC Link Bench MCP跑双摄→RAW→HDMI数据链回归、解释结果和边界；含工具选择、禁止shell sleep、结果产物位置及当前通过范围。
---

# soclink MCP：SoC数据链验证

## 接口（本机DSH会话已安装并实测）
MCP server `soclink`，由项目内 `hw/soc/sim/link/harness_bundle/cordis.patch.yml` 配置为stdio，入口Windows Python `-m soclink.mcp_server`，cwd=`hw/soc/sim/link/runner`，需要`SOCLINK_ROOT`与`PYTHONPATH`。可用工具：

- `link_health`：版本/根目录/WSL/Verilator可用性。
- `link_list_profiles`：可选DUT构建配置与缓存状态；`link_list_scenarios`：场景名/描述/profile/kind。
- `link_run({scenario,timeout_s?,wait?})`：开始运行；默认server端阻塞至终态/超时，超时返回job_id则用`link_wait`，**不要shell sleep/轮询**。
- `link_status` / `link_result({job_id,detail:"summary"|"full"})` / `link_log({job_id,max_bytes})`：非阻塞状态、结构化checks/指标、日志尾部。
- `link_list_jobs({limit})` / `link_cancel({job_id})`。
- **本轮新增（共 15 工具）**：`link_list_artifacts({job_id})`（列出 job 目录文件/大小/类型）；`link_read_artifact({job_id,name,max_bytes?})`（限长读文本，拒绝越权路径/二进制）；`link_validate_scenario({scenario})`（只读校验 YAML/图片640×480 RGB/CRCs/构建缓存，不跑仿真）；`link_get_frame_image({job_id,pair,side:"left"|"right",mode:"golden"|"captured"|"diff"})`（写 `frameimg_<side>_<pair>_<mode>.png` 到 job 目录，返回 640×480 路径与 mismatch 统计；diff 中相同像素灰度、不同像素红；golden 取自 `frames_<side>.hex`，缺失时回退输入 PNG）；`link_cleanup_jobs({keep=5,apply=false})`（默认 dry-run/不删；仅 apply=true 删最旧目录，绝不删 queued/running 或无可读 job.json 的目录）。实测 `e2e_raw_3pairs` 场景 ok、PASS job `20261223-203647-46a5` pair0 left diff 0/307200 mismatch、dry-run keep=5 列出 7 个旧 job（约 27.8 MB）。
- `list_mcp_resources`等资源发现无用，soclink不声明资源。

CLI等价（人类/CI）：在 `hw/soc/sim/link/runner` 下 `python -m soclink.cli run e2e_raw_3pairs`。文档在`../link/README.md`、`../link/SPEC.md`；注意该README可能被非UTF8工具保存导致PowerShell默认读乱码，可用Python按UTF-8解码或直接查`artifacts/jobs/<id>/result.json`。

## 当前场景与范围（2026-12-25）
- Profiles：`raw_axiram`（idle SGM stub）、`full_stub`（协议合规确定性 SGM stub）、`full_rtl`（真实冻结 D64 SGM RTL + workspace `RTL/sgm_pango_ram*_sim.sv` 行为模型）。
- `boot_check`（M0a，raw_axiram）：复位/PLOCK/DDR init done/UI LED、UART PING→OK PONG、STATUS前缀；几ms仿真、wall约10–20s。最近历史job PASS；结果以即时link_run为准。
- `e2e_raw_3pairs`（M1，raw_axiram）：双路OV5640 DVP图像帧→RAW缓冲→frame_mgr→display→RGB565→TMDS符号编码，重建完整1920×1080 HDMI帧，核对左右区域逐像素bit-exact、pair顺序、非RAW/PSEUDO区黑、frame shape。约256–270s wall（4–4.5min）、108ms仿真；`e2e_raw_real_1pair` 用真实摄像对约80s。
- **M2 全链路** `e2e_full_stub_real_1pair`（`full_stub`，真实摄像对 `assets/real_left_640x480.png`/`real_right_640x480.png`）：真实 rect（identity LUT）→ sgm_in_dma → bridge → 合规 stub → pseudo writer → display/TMDS。核对 RAW 逐像素、CORR gray+mask CRC、PSEUDO 逐像素/CRC vs stub 公式 golden、pseudo lag（`j_P<=i`，最终收敛）、`sgm_ready`/rect_done/sgm_started/sgm_done、错误位。实测 **PASS** job `20261225-160032-f4ec`，wall 624.9s，sim 258.13ms；PSEUDO CRC `d7e828e7`，valid 298595。
- **M3 真实 SGM 全链路** `e2e_full_rtl_1pair`（`full_rtl`，真实摄像对）：真实 D64 `sgm_axil_top`，pseudo vs 独立参考模型 golden `verify.pseudo_crc32: ["7844cafb"]`。实测数值 **PASS** job `20261225-155110-d658`，wall 1062.4s，sim 274.79ms；pseudo CRC `7844cafb`、valid 301626。`e2e_full_stub_2pairs`（真实对+pair B）为长场景（~15–18min），按需异步跑。
- 真实图像与 golden：`assets/real_pair_README.md`、`assets/real_pair_golden.json`、`assets/real_pair_d64/`、`hw/soc/tools/real_pair_golden.py`；离线 rect golden `tb_rect_engine` 验证通过。
- 运行长场景：`wait=false`/CLI 后台启动，随后 `link_wait`；先重启/确认 soclink MCP 服务载入新 runner。`link_result`摘要含`status/verdict/checks`、build hash/wall/sim时长；完整细节`detail:"full"`或读 `link/artifacts/jobs/<job_id>/result.json`。
- 场景定义 `link/scenarios/*.yaml`；构建缓存键含 profile+源 hash，改 RTL/stub 会自动重编（见 `build.py`）。完整链验证报告：`hw/soc/sim/reports/M2_M3_FULL_CHAIN_REPORT.md`。

## 重要边界
- `ddr3_std_sim`是AXI_RAM+可调延迟模型，不是真实HMIC加密IP；`MEM_EQUIVALENCE.md`记录Gate E单master BFM范围，未证明8主并发排队/真实刷新/初始化延迟。任何通过只能表述为AXI_RAM模型/当前profile。
- `raw_axiram` 的 SGM 是 idle stub，PSEUDO 区域应黑；不能把 raw e2e pass 当 SGM 算法/伪彩正确。`full_stub` 验证 rect/桥/伪彩/所有权链路；`full_rtl` 才验证真实 D64 SGM 数值（与参考模型 golden 比）。
- **性能诊断与优化（2026-12-25/26）**：TB 输出 `DDRSTAT`/`DDR_STATS`（DDR slave + 8 master 字节/事务/burst 长度/等待），runner 写入 `result.json.perf.ddr`；诊断（[PERF_DDR_BANDWIDTH_DIAGNOSIS](../../Pango_version_project/sgm_4_path_dsh/hw/soc/sim/reports/PERF_DDR_BANDWIDTH_DIAGNOSIS.md)）：总字节带宽约 223 MB/s（~5.6% 峰值），**不是带宽不足**，是单 beat 事务 + 单事务串行 `axi_interconnect` 仲裁/延迟（未改互联 IP）。已优化 `soc_rect_engine` LUT/source row 读取（5×8-beat burst）、`soc_sgm_in_dma`（每256px左右各8-beat）、`soc_pseudo_writer` mask 读取（4KB 安全门控的 3-beat burst）。160ms perf probe：AR 134,496→59,572、len0 91,296→48、display `m_ar_stall[4]` 1.6M→0.78M cycles、不完整帧 8→0。full_stub job `20261226-010651-d0c0` PASS（0 incomplete frames，432.58s wall / 174.87ms sim）。`perf_probe_full_stub_real_1pair` 为 160ms 诊断场景（非验收）；4KB 边界已核查 12,000 burst 0 violation。
- **SGM boot-init 修复**：`soc_sgm_bridge.sv` 已在 reset 后自动 probe/config；旧 v0.15-CLK4 位流不包含此修复，需重新 PnR 后使用新位流（以 `pdsflow` 最新报告为准）。
- `soc_ov5640_init_sim`为fast_shim；不验证真实SCCB上电时序/相机物理；Verilator二值无X；TMDS抓取在OSERDES前10-bit符号，输出串行器为桩，pin级742.5MHz串行未测。
- 因此soclink适合快速数据链回归/缺陷复现；P1 cocotb（模块）与PDS时序报告、ModelSim DDR3 BFM是独立证据层，三者不能互相替代。
