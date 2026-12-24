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

## 当前场景与范围（2026-12-23）
- `boot_check`（M0a，raw_axiram）：复位/PLOCK/DDR init done/UI LED、UART PING→OK PONG、STATUS前缀；几ms仿真、wall约秒级。最近历史job PASS；结果以即时link_run为准。
- `e2e_raw_3pairs`（M1，raw_axiram）：双路OV5640 DVP图像帧→RAW缓冲→frame_mgr→display→RGB565→TMDS符号编码，重建完整1920×1080 HDMI帧，核对左右区域逐像素bit-exact、pair顺序、非RAW/PSEUDO区黑、frame shape。典型约270s wall（4.5min）、108ms仿真；`timeout_s`给足（如900）并让server阻塞等待，勿开大量重复job。
- `link_result`摘要含`status/verdict/checks`、`mem.equiv`、build hash/wall/sim时长；完整细节`detail:"full"`或读`link/artifacts/jobs/<job_id>/result.json`。
- 场景定义是 `link/scenarios/*.yaml`；`raw_axiram`构建缓存由源hash决定，改了RTL会自动重编（具体看jobs.py/build.py）。

## 重要边界
- `ddr3_std_sim`是AXI_RAM+可调延迟模型，不是真实HMIC加密IP；`MEM_EQUIVALENCE.md`记录Gate E单master BFM范围，未证明8主并发排队/真实刷新/初始化延迟。任何通过只能表述为AXI_RAM模型/当前profile。
- SGM是idle同端口stub（v1仅验camera→RAW→HDMI）；PSEUDO区域应黑。不能把e2e pass当SGM算法/伪彩正确。
- `soc_ov5640_init_sim`为fast_shim；不验证真实SCCB上电时序/相机物理；Verilator二值无X；TMDS抓取在OSERDES前10-bit符号，输出串行器为桩，pin级742.5MHz串行未测。
- 因此soclink适合快速数据链回归/缺陷复现；P1 cocotb（模块）与PDS时序报告、ModelSim DDR3 BFM是独立证据层，三者不能互相替代。
