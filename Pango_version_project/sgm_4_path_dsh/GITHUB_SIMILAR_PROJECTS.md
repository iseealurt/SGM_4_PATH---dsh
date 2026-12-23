# GitHub 类似项目调研记录

检索日期：2026-12-22。检索途径：GitHub 仓库搜索 API、公开仓库元数据、各仓库默认分支 README、部分公开源码/文档。**仅做了资料调研，没有克隆执行或编译下列项目，也没有把任何第三方源码复制进本工程。**

## 结论

没有找到一个同时满足以下全部条件的公开项目：

`盘古200K MINI / J26双摄 / Standard AXI4 HMIC_S / D=64四路径SGM / LUT语义 / HDMI1080p60直出`。

最接近的公开项目分四类：

1. 同芯片新项目但算法/板卡不同；
2. 同款200K MINI的相机采集参考；
3. 老款MES50HP同板实际跑过的双OV5640采集/显示参考；
4. Xilinx平台上的双目/SGBM算法实现。

## 1. 最值得先看的两个 PG2L200H 项目

### FZ-XiaoXi / DoubleCameraPG2L200H

- 链接：https://github.com/FZ-XiaoXi/DoubleCameraPG2L200H
- 检索时状态：0 star、0 fork，默认分支 `main`，创建/最后推送 2026-12-21；API 报告仓库大小 0 KB 但实际能列出78个文件和可读源码；Python API 列到8次提交（最早2026-12-19），无 LICENSE 文件/无 SPDX 许可证。
- 自述：紫光同创 **PG2L200H-6IFBB676**，**盘古200Pro+（MES2L676-200HP核心板 + MES2L676-BASE-V1.2）**；双 OV5640 `DOUBLE-DVP-OV5640-1113` 接 **MES-FMC-LPC-IO J2（Bank L6）**，1280×720@30 RGB565，纯硬件1080p60 HDMI，双路图像实时拼接/融合，带自动景深、动态规划最优缝合线、千兆UDP标定。
- 实际源码内容（公开树）：`DoubleCameraProj/DoubleCameraProj.pds`、`constraint/double_cam_sys.fdc`、双OV5640 DVP capture/SCCB RTL、板级DDR3控制器与256-bit AXI master、1080p HDMI/MS7210配置、图像去畸变/拼接RTL、PC标定工具与文档。给出了 PDS 2025.2、综合资源、`All Constraints Met`、板级测试数字。
- 与我们的交集：
  - 同系列芯片、同款摄像头模组、相同原始双目RGB565规模、目标含1080p60 HDMI输出；
  - 有PDS 2025.2 PG2L200H工程、双OV5640初始化、DDR3视频缓存、1080p时序、标定/去畸变等可借鉴模块；
  - **不是我们的最终SoC**：它是图像拼接/融合，不是SGM视差；板卡、引脚、连接器不同（200Pro+ FMC J2/BankL6，不是MINI J26）；它使用HDMI TX芯片方案，不直接等同MINI的GTP TMDS直出路。
- 关键保留意见（来自公开内容核对）：
  - 仓库极新、0 star、**无许可证**；README/work.md里的性能、实板与标定结论是作者自报，未见独立复现；不能把代码直接并入产品。
  - `work.md` 写“J20→ADJ、J24→2V5 为L6供2.5V VADJ以匹配OV5640 IO”，但仓库实际 `double_cam_sys.fdc` 统计到相机等普通IO均为 `PAP_IO_VCCIO=3.3 + LVCMOS33`（未见VCCIO2.5属性）。这两者不一致，电气方面不能照抄，需作者解释或实测。
  - `ov5640_sccb_cfg.v` 的SCL是推挽 `output reg`，顶层 `cmos1_scl` 为output；Reset也是output。它并未采用开漏SCL/RESET，不能作为电平安全设计依据。
  - 仓库的 `ddr3_ip/ddr3_test.idf` 是 **HMIC_S v1.10、生成器2022.2-SP6.4**，没有 `AXI_STANDARD_EN/AXI_REDUCED_EN`；即不是我们已生成的 v1.16a Standard AXI4 控制器。
- 用途建议：读它的设计报告、PDS2025.2工程组织、双DVP采集、SCCB配置表、DDR仲裁与1080p时序；不建议整仓照搬或把其电气/“AXI4”标签当最终依据。

### LiaoZiqi-GZFLS / cam2lcd_200mini_public

- 链接：https://github.com/LiaoZiqi-GZFLS/cam2lcd_200mini_public
- 检索时状态：0 star、0 fork，默认 `main`，创建/推送约2026-12-11，单次公开提交；仓库自有代码/文档MIT，厂商IP/比特流不包含。
- 自述/实测记录：**盘古200K-MINI（PG2L200H + MES-PG2L676-Mini Base）**，OV5640→DDR3→7寸LCD；最终双摄版本是模块两路初始化，KEY2分时切换显示其中一路（**不是同时双目立体采集**）；1024×600 LCD，报告实测约14–15fps；VADJ=3.3V；相机插J10 CAM0，LCD接J26；上板使用PDS 2025.2。
- 公开文件：顶层 `rtl/cam2lcd2_top.v`、UART遥测、缩放/高斯实验RTL、testbench/黄金脚本、流程/烧录脚本、`DELIVERY_REPORT.md`、SPI Flash指南等。厂商DDR/framebuf/camera/HDMI/PLL等IP和比特流省略，不能直接完整重建。
- 特别有价值的实板经验（作者自述，未由我们复现）：
  - 杜邦线/松接触会造成固定列错位、颜色坏；短直插可靠。
  - OV5640模组VSYNC存在大量假沿，最终用行包络/消隐间隔判帧尾。
  - 自写`wr_buf`行尾半排空会造成半新半旧行/帧内横移，需精确整行或回滚。
  - 有短行、相位锁定、首帧等具体问题记录，适合作为上板调试检查表。
- 与我们的差距：它接J10不是J26；分时切换不是同时双路；无校正/SGM/伪彩；用的是厂商旧相机/缓存代码，不是v1.16a标准AXI集成。它仍是**同款MINI上最有参考价值的相机实际可用案例**之一。

## 2. 老MES50HP同板运行过的项目

### MongooseOrion / FPGA-Image-Recognition

- 链接：https://github.com/MongooseOrion/FPGA-Image-Recognition
- 状态：17 star、GPL-3.0、默认 `master`、2023-03创建、2025-04有更新；Pango Design Suite Lite 2022.2、PGL50H-6FBG484、MES50HP。
- 内容：双OV5640模组，1280×720；一路YUV422/JPEG2经UDP送PC做YOLOv3目标检测，另一路RGB565经DDR3、HDMI显示；包含RTL、约束、比特流、上位机与文档。
- 价值：同旧板、同双OV5640、DDR3、HDMI、UDP的真实设计，可看MES50HP相机初始化、DDR/HDMI数据流和引脚约束。注意GPL-3.0（如果分发衍生作品要评估许可证），而且功能只是采集/传输/显示+PC识别，不是硬件SGM。

## 3. Xilinx平台的双目/立体匹配算法参考

### yangjl-cs / stereo-vision-fpga

- 链接：https://github.com/yangjl-cs/stereo-vision-fpga
- 状态：94 star、22 fork，Python API无SPDX许可证；2019创建、2022推送；有对应论文：Gang Wu, Jinglei Yang, Hao Yang, “Real-time low-power binocular stereo vision based on FPGA”, JRTIP 19(1):29–39 (2022)。
- 平台：Xilinx **PYNQ-Z2 / Zynq**，Vivado+HLS 2018.2；双OV5640模组经Raspberry Pi GPIO连接，FPGA出视差图/深度到HDMI。含HLS C++、Vivado Tcl、SDK软件、IP repo。
- 关系：属于直接的双目立体视觉系统，可参考相机标定、采集/显示、硬件加速架构和论文；核心是HLS/Zynq PS-PL，不是Pango纯RTL，也没有我们冻结的Census/P1/P2/后端语义。较早的原始仓库 https://github.com/zhutmost/stereo-vision-fpga （33 star）有原始代码与作者列表；yangjl-cs是后续更新版本。无明确许可证，复用前需联系作者。

### EscapeTHU / SGBM_FPGA

- 链接：https://github.com/EscapeTHU/SGBM_FPGA
- 状态：40 star、14 fork，无SPDX许可证；默认main；2022-12创建/2023-03更新。
- 内容：中文SGBM硬件实现教程/PDF、C++ SGBM软件仿真、Verilog `census.v`、`origin_cost.v`、`aggregate.v`及PS-PL工程；Xilinx Zynq/Vivado/Vitis，PL用Verilog，部分Census/代价计算/聚合模块可独立阅读。
- 关系：算法层更接近我们的Census+代价聚合+SGBM；但它是Xilinx SGBM、块/流水结构未与我们的四路径D64冻结语义对齐，不能直接替换。适合作为Verilog写法、Census/代价模块划分和软件黄金对照的参考；无许可证，别直接复制。

### 其他检索命中（相关性较低/更需验证）

- Oneiben/stereo-depth-estimation-sgm（7 star）: https://github.com/Oneiben/stereo-depth-estimation-sgm ，Jupyter为主的SGM软件参考/FGPA-oriented对照，不是Pango可用RTL。
- klmn590/riscv-stereo-depth-soc（0 star）: https://github.com/klmn590/riscv-stereo-depth-soc ，自述RISC-V+Census/SGM SoC，公开资料少，需仔细审阅。
- santi-rwx/Binocular-Stereo-Vision-over-FPGA（3 star）: https://github.com/santi-rwx/Binocular-Stereo-Vision-over-FPGA ，PYNQ-Z2、双OV5640、VHDL StereoLBM、离线标定/校正；Xilinx平台，块匹配非我们的SGM。

## 4. 对当前迁移的建议

1. 先读 Liao 的 `DELIVERY_REPORT.md` 与 `cam2lcd2_top.v`：它最贴近盘古200K MINI实际板级，能帮助避开相机启动、vsync、行缓存和飞线问题；它不含最终SGM/Standard AXI，不照抄缺失的厂商文件。
2. 再读 FZ 的 `work.md`、`docs/`、DVP捕获/SCCB与1080p时序代码：同PG2L200H且目标1080p60，可启发无锁帧同步、去畸变和流水线；但把无LICENSE、极新0star、电气与AXI版本不一致当作高风险信号，先审阅/复现，不并入交付。
3. 算法仍以本项目既有冻结RTL/黄金为准；EscapeTHU/yangjl只用于交叉理解，不改变四路径D64基线。
4. 未找到可直接使用的完整PG2L200H Standard AXI4 HMIC_S + D64 SGM集成，因此这条集成路线仍需我们自己完成；已生成的v1.16a IP和官方BIST全流程结果是目前最直接的平台证据。
