# 2026 FPGA竞赛紫光题目二：GitHub端到端畸变校正实现调研

日期：2026-12-23。检索来源为GitHub仓库元数据、README、公开RTL与官方赛题摘要；未克隆运行/复现性能。各仓库多为0–2 star、无明确开源许可证、结果自报，只能作架构参考，不可直接复制为产品代码。

赛题（公开摘要）：基于紫光同创FPGA的任意角度图像畸变矫正；含图像采集/显示、径向/切向畸变、双线性重采样、任意角姿态、自适应增强等。2026年参赛实现通常针对1280×720@30或1080p单目，不等同我们的双目标定+立体校正SGM SoC。

## 代表项目

| 项目 | 平台/目标 | 映射/重采样如何实现 | 校准参数或LUT放哪 | 证据/限制 |
|---|---|---|---|---|
| [distortion-correction-team/FPGA-Real-time-Distortion-Correction](https://github.com/distortion-correction-team/FPGA-Real-time-Distortion-Correction)（2 star） | PG2L100H-6IFBG676、OV5640→DDR3→720p30 HDMI、PDS2022.2-SP6.4 | **实时定点Brown–Conrady五项**：`distortion_interpolation_ctrl.v`用归一化坐标、r²/r⁴/r⁶、k1r²/k2r⁴/k3r⁶、切向p1/p2，多级乘法流水算反向映射源坐标；双线性由行缓存供2×2邻域。坐标/系数Q16.16/Q12.8等 | 五畸变系数+内参+三轴角通过单路UART配置，默认初值在RTL寄存器，帧边界原子生效，**README无Flash查表**；`CORDIC.v`只计算旋转sin/cos，用于三轴仿射，不用于径向畸变 | README称全流水1 pixel/clock，约19拍矫正、pix_clk Fmax77.63MHz；无LICENSE、自报 |
| [912306919/pango-fpga-distortion-correction](https://github.com/912306919/pango-fpga-distortion-correction)（0 star） | 盘古100Pro+ PG2L100H、OV5640/RK?→DDR3→720p30 HDMI，PDS2022.2 | `rtl/distortion_map.v`：**7级定点流水Brown–Conrady反向映射**，常数K1/K2/P1/P2为Q30、FX/FY等Q16，输入动态参数`k1_dyn...`可覆盖；128行4-bank行缓存+双线性，13级总流水（README口径） | 畸变系数为RTL参数/`distortion_param_ctrl`动态寄存器；UART/IMU可改角度；Gamma另有`gamma_lut_hex`小型查找表。无整帧raw映射Flash存储 | 自报LUT11298/66600、DRM137/155、WNS+6.137；未附许可证；厂商demo需另取 |
| [AR121-a1/fpga-image-distortion-correction](https://github.com/AR121-a1/fpga-image-distortion-correction)（0 star） | PG2L100H单目、OV5640、板端标定、条带缓存流水，1080p30/720p记录 | README：RAW8→去马赛克/降噪→RGB565缓存；输出像素经**统一仿射+Brown二阶径向/切向模型反查源坐标**，共享tile缓存四邻域、双16行条带。源码`donor/brown_conrady_map_credit_external_frame_p250.v`接收归一化/仿射/k1/k2/p1/p2/fx/fy/cx/cy等定点描述符，按帧快照计算映射；`output_ram[0:63]`只是输出弹性缓存不是整帧LUT | 校准服务为片内处理器+硬件前端，参数经帧边界提交；有Python标定/Q16.16参数与固件hex。未发现把整帧映射表固化Flash | README明确厂商IP未公开、公开树不能独立重建；报告保留3个DDR→PHY setup违例(-0.065ns)，真实镜头标定/画质仍待验收，无LICENSE |
| [Yuehuan111/c129-fpga-vision-final-20261104](https://github.com/Yuehuan111/c129-fpga-vision-final-20261104)（0 star） | 老PGL50H盘古50板、OV5640鱼眼、DDR3、IMU、720p30 | **混合：系数→在线生成映射表→查表重采样**。公开`rtl/map_build_controller_complete.v`从配置寄存器取fisheye/geometry系数，生成映射项，经`s...`/256-bit写控制器批量写入DDR两个map bank（默认MAP0_BASE=0x01800000、MAP1_BASE=0x02800000）；运行引擎使用生成后的表。 | 标定JSON/Q16.16/鱼眼参数与上位机；映射表**运行时生成放DDR**，不是预先算好整幅存Flash | README自报LUT30263、APM79.5/84、DRM92/134；板端日志而非独立复现，无LICENSE；PGL50H非PG2L200H |
| [zyxw111/fpga-arbitrary-angle-distortion-correction](https://github.com/zyxw111/fpga-arbitrary-angle-distortion-correction)（1 star） | PG2L100H+FPGA/RK3568 PCIe | 当前只完成PCIe DMA/彩条测试；README明确“畸变矫正尚未实现” | 不适用 | 不算端到端校正实现，故不作算法依据 |

另有`dgre71626-cmyk/...PDS`等仓库README几乎只有赛题描述，资料不足，未作为结论依据。

## 对我们SGM SoC的启示

1. **2026竞赛端到端方案的主流是“小规模校准系数+实时定点多项式流水求逆映射”，不是把整幅dx/dy映射表存Flash。** Brown–Conrady径向(k1,k2,k3)+切向(p1,p2)只几个参数，片内乘法/加法流水计算；CORDIC在代表项目中只用于旋转sin/cos，而不是逆畸变多项式本身。
2. **若需要任意角度/在线切换，必须实时计算或片上重建表。** 预先把每个可能角度的整幅LUT都存Flash不现实，所以竞赛项目用参数化模型/IMU角或运行时map builder。
3. **混合LUT方案也存在**：Yuehuan从少量系数在FPGA运行时生成映射写到DDR，再用表取样；持久化的是小参数不是整幅表。这条可借鉴来替代“从Flash搬raw LUT到DDR”，但必须实现映射生成器/标定交付并接受启动时间/额外DDR与资源。
4. **我们的任务不同**：当前规格是固定已标定双目+复合Bouguet立体校正，使用`rectification_lut_left/right.raw`（每目614400B的复合去畸变+立体校正dx/dy），常规查表+双线性，不做任意角度/IMU。它比在线重算多项式更直接、数值冻结、适配FPGA；单颗16MiB位流剩余空间容量也足够放两份LUT。Flash归属/用户可读性未定并不构成必须改CORDIC的理由。
5. 若决定改在线计算路线：仅用CORDIC算cos/sin不足以得到Brown–Conrady逆映射；需要定点归一化、径向/切向多项式或迭代逆、乘以焦距再双线性，还要把双目立体校正的旋转/投影合并进模型。会更换现有黄金、位宽、资源和时序，需用户明确修改规格。作为可选备选：①系数硬编码/小ROM+每像素定点计算；②片内map builder→DDR表→既有重采样核；③保留预计算LUT从用户Flash或调试加载。
6. 所有检索到的2026项目多为低星、无许可证、自报结果，适合学习算法分工/流水线/参数更新方式，不能直接搬代码或当性能签核。
