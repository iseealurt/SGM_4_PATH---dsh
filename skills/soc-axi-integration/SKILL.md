---
name: soc-axi-integration
description: 把HMIC_S v1.16a Standard AXI4、D64 AXI-Lite计算核、相机与显示集成时的开源AXI库、DMA/仲裁方案和接口约束。
---

# SoC AXI Integration

## 可用资产
- 生成的标准DDR：`Pango_version_project/sgm_4_path_dsh/ipcore/ddr3_std`，v1.16a，PG2L200H-6-FBB676，125MHz输入/1000Mbps，32bit DDR，AXI数据256bit，AW/ARADDR30bit、ID8、INCR (`awsize=5`对应32B/beat)。`define.vh` active `AXI_STANDARD_EN`+`CONTROLLER_PHY_MODE`，端口有完整B/R/WLAST等与APB/debug；不是Simplified。官方BIST全流程All Constraints Met已留证但未上板。
- 开源MIT库`third_party/verilog-axi`（alexforencich，commit516bd5da）。含axi_interconnect/crossbar/adapter/register/fifo/dma/cdma/ram。上游已标记deprecated但有许可证完整。
- `hw/axi_lib_probe/build/axi_lib_probe.pds`编译全部rtl并以axi_interconnect为探针，0错误。PDS必须SystemVerilog模式：`set_option -options {top_module {...} verilog_standard {SystemVerilog}} [get_filesets design_1]`，否则`$error` Verilog-4304。
- 已综合UART探针`hw/soc/build/uart_probe/soc_uart_probe.pds`（LUT40/FF54）；line_rx探针`hw/soc/build/line_probe/soc_uart_line_probe.pds`（LUT537/FF1041）；reset sync探针`hw/soc/build/rst_probe`（FF2）。这些并非整机。

## 架构建议
- 用户允许仲裁/DMA复用开源或现成IP，不重新造轮子。优先verilog-axi负责多主DDR互连、宽度/寄存器隔离、批量DMA；相机DVP打包/时间戳、校正定点访问、SGM逐像素AXI-Lite桥、伪彩/叠加为定制RTL。
- **实际SGM部署核是AXI-Lite stream而非旧文档AXI4-Full64**：桥从CORR_L/R按光栅序取左右灰度→16bit `{right,left}`逐像素AXI-Lite写DATA_IN（307200次，等B/节流）；输出读STATUS.OUT_WORD_VALID后读LO/HI释放（307200字）。GMII open-source DMA产生AXI4内存映射，需定制AXI-Lite master/stream adapter与512/256bit宽到像素解包，不能直接接错。
- DDR物理层只经标准AXI4从口；逻辑字节地址分见spec§6（RAW每cam4×1MiB；CORR等）。IP地址宽30覆盖1GiB；验证size/INCR/4KiB边界/ID/响应。相机/校正/DMA/DISPLAY多主需按显示低延迟与计算公平仲裁，所有权引用防止覆盖在途/显示槽。
- 整机硬件建议分步：先无摄像头的DDR+AXI互连+核心静态顶层可综合/收敛；再接UART/CSD、外设；最后显示PLL/TMDS。到交付前必须真实全流程bitstream或至少板级顶层P&R+时序报告；未接完整功能不要声称整机完成。
