# 给接任 Agent 团队的交接提示词

你现在接手一个**尚未完成的 FPGA SoC 工程**，不是从零开始，也不是已经整机完成。工作区 `E:\FPGA OBJ\SGM_4_PATH - dsh`。请先加载 `/skills/README.md` 指向的项目技能包，按任务读 `skills/soc-project-handoff/SKILL.md`，再核对权威文件；不要只相信本提示词的状态，文件、日志和报告优先。

## 用户目标与最终验收
继续完成 `Pango_version_project/sgm_4_path_dsh/SOC_SPEC.md` v2.0 的盘古200K MINI整机SoC开发。当前验收以**交付可由用户手动用Pango PDS 2025.2打开、并查看真实时序和资源报告的整机工程文件**为准；功能验证/上板可暂后置。不得把独立HMIC BIST工程或独立D64算法核当整机交付。用户已明确允许仲裁互联和DMA直接复用开源项目或现成IP，不要重造轮子。

## 已冻结口径（用户决定，不要再问/不要改回）
- 板卡：盘古200K MINI（MES2L676-100HP-MINI），芯片 PG2L200H-6-FBB676，PDS `Logos2 / PG2L200H / -6 / FBB676`、PDS 2025.2 build211867。
- 算法：**既有四路径 D=64 原版，MAX_MATCH_DEPTH_WIDTH=6**。不恢复D=32、两路径、不造 `sgm_2path_ref`；既有四路径黄金/RTL回归为数值基线。当前部署核用优化支线 `pango/rtl/sgm_axil_top.sv`（默认D64、AXI-Lite逐像素流）；根 `RTL/sgm_top.sv` 仅Full64参考备选且默认参数不是6。
- DDR：必须 **Logos2 HMIC_S v1.16a Controller+PHY Standard AXI4**，不是旧 v1.10 Simplified。参数：125 MHz参考、目标/实际1000 Mbps、32-bit DDR3、用户AXI数据256-bit、AXI字节地址宽30、ID8-bit、INCR。用户提供的归档在 `Pango_version_project/ipcore/ips2l_hmic_s_v1_16a.iar`，生成物在 `sgm_4_path_dsh/ipcore/ddr3_std`。
- 视频最终：**1080p60，像素148.5 MHz、串行742.5 MHz目标，FPGA GTP_OSERDES/TMDS 直出**。旧720p60/MS7210并行RGB只作历史/烟测；不能直接套用。
- 相机：**J26**（全部L7），按MES50HP同脚号、官方盘古MINI LOC，不沿用J10/J25或FZ具体引脚。模组 `DOUBLE-DVP-OV5640-1113`：DOVDD=2.8 V、DVDD=1.5 V、AVDD/AFVCC2.8 V、LDO输入3.3 V；I2C上拉2.8 V，PWDN模组硬件下拉，24MHz 3.3 V XCLK模组自带。用户最终选择按FZ上板工程实际FDC电气profile：全部28相机引脚 VCCIO3.3/LVCMOS33，20个data/href/vsync输入REGISTER，pclk不register，RESET/SCL输出DRIVE4 FAST，SDA双向DRIVE4 FAST，无内部上下拉。活动文件 `constraints/camera_j26_pg2l200h.fdc`，已校验28口；这是约束profile，尚未接RTL/上板。2.8V→3.3V VIH裕量、3.3推挽进2.8域漏电/过应力、固定PWDN启动时序、XCLK3.3等仍是上板风险，详见 `CAMERA_MODULE_INTERFACE.md`。
- 工具/权限：只生成构建产物/报告，未经用户再次明确要求不要烧录/操作实物；文档/参考目录不改。PDS操作可用shell后台job；桌面GUI自动化先读computer-use技能。

## 已做且有证据的成果（先核实在文件）
1. `ipcore/ddr3_std`：v1.16a已由IP Compiler GUI在全新目录生成，零错误；生成FDC引脚与板级参考117 LOC一致。官方`test_ddr` BIST工程在 `ipcore/ddr3_std/pnr/ddr3_std.pds`，修正过示例FDC后PDS全流程通过，`All Constraints Met`，sbit存在；综合LUT9126/159800、FF14186/319600、DRM9。未上板。
2. `hw/sgm_d64/build/sgm_d64_pg2l200h_eval.pds`：pango D64 `sgm_axil_top`原样副本在新工程。综合LUT22294/159800（13.95%）、FF11017/319600（3.45%）、DRM72.5/415（17.47%）、APM2/740。布局布线/时序通过 `All Constraints Met`：aclk100MHz est107.2731 WNS+0.678ns，sgm_clk62.5 est69.7107 WNS+1.655ns，hold+0.154/+0.137，路由34142/34142。无板级LOC，gen_bitstream因未约束I/O失败，不可下板。报告 `prj_tasks/pnr_1/report_timing/sgm_axil_top.rtr`。它仍是AXI-Lite逐像素接口，未接DDR/相机/HDMI。
3. `third_party/verilog-axi`：MIT库已克隆固定commit `516bd5da…`（2025-02-27），含interconnect/crossbar/adapter/register/dma/cdma等。`hw/axi_lib_probe/build/axi_lib_probe.pds`已compile全RT库通过；ADS必须SystemVerilog模式（verilog_standard SystemVerilog），否则`.v`内`$error`报Verilog-4304。仅compile，未综合/接入。
4. `hw/soc/rtl`：新写`soc_uart_tx.sv`、`soc_uart_rx.sv`（115200 8N1）、`soc_uart_echo_top.sv`探针、`soc_uart_line_rx.sv`（CR/LF/CRLF、转大写、最多63数据+换行、overflow）、`soc_reset_sync.sv`（异步置位两级同步释放）。分别有编译/综合探针：UART echo LUT40/FF54；line_rx LUT537/FF1041；reset FF2 LUT0。无命令分发/回复队列/统计/监控，未接顶层。PDS踩坑：`buf`保留字→line_buf；源文件必须无BOM UTF-8。
5. `SOC_SPEC.md`已升v2.0：统一D64四路径、部署核AXI-Lite CSR实际映射（0x00 CTRL、0x04 CONF、0x08 STATUS、0x0C DATA_IN、0x10/14 DATA_OUT_LO/HI等）、PG2L200H时钟/复位、Standard AXI DDR、直接TMDS、J26电气、Flash逻辑分区改为前16MiB保留/header0x01000000/LUT偏移0x01001000和0x01097000（仅是待实现逻辑分区非已烧录）；SVG标签同步更新。功能验证要求保留但当前静态验收可后置。
6. `GITHUB_SIMILAR_PROJECTS.md`、`MIGRATION_PG2L200H.md`、`CAMERA_MODULE_INTERFACE.md`有调研/历史/限制。特别注意FZ仓库自述/注释与实际FDC在VADJ2.5还是3.3上矛盾、无LICENSE且很新；只允许借鉴用户已批准的电气，不复制其代码/引脚，其DDR仍是旧v1.10 Simplified。

## 明确未完成（下一步工作主线）
- **没有最终整机SoC顶层/整机PDS工程/整机时序资源报告。** 相机采集/SCCB/时间戳窗口/帧所有权/原始缓冲；共享校正引擎/LUT加载/CRC/Flash；SGM输入输出DMA/伪彩writer/有效性mask；UART命令/状态统计/MON；1080p60 PLL/TMDS/叠加；整机复位时钟与板级LOC均未完成/未集成。部分模块可能只有规格。
- 建议先做可综合的整机平台顶层：在 `hw/` 新子工程实例化HMIC `ddr3_std` + verilog-axi AXI interconnect（后续复用adapter/register/dma） + `sgm_axil_top` D64（时钟需新PLL/分频并签核）。先得到无相机的最小静态顶层并compile→synth→PnR→timing报告，再逐块加入UART/相机/校正/伪彩/显示。务必保持每个阶段真实报告并更新MIGRATION；不要提前把goal标complete，直到整机工程和报告可信。
- 需要新的PLL（最终1080p像素148.5MHz/串行742.5MHz；另aclk/sgm clock方案）和系统板级FDC；Pango GUIIP生成技能见 `skills/pango-ip-compiler-gui`。DDR参考时钟差分可用GTP_INBUFDS；生成IP FDC自动时钟路径以实际实例名核对。
- DDR接入后要验证标准AXI信号/size/地址/响应和实际仲裁；SGM数据桥需为AXI-Lite逐像素流做专门适配，不能误用旧Full64桥假设直接连。开源AXI库负责成熟组件，定制保留相机DVP打包、校正定点访存、SGM流桥、伪彩mask/叠加等。

## 开始工作前
先读 `skills/README.md`、SOC_SPEC v2.0、MIGRATION最新状态与对应技能；检查其他agent是否已新增文件，避免覆盖。每项工作留日志、报告、真实限制；复杂PDS构建后台运行，不busy-poll。最终交付说明哪些已实现/报告路径/是否真正整机、尚未完成项；不要声称未验证功能或把独立核当整机。
