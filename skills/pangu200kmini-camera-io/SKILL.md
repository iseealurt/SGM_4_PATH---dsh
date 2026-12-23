---
name: pangu200kmini-camera-io
description: 在盘古200K MINI上处理双OV5640 J26接线、2.8V模组与3.3V FPGA Bank电气、活动FDC和上电/SCCB风险；不得混用其他板卡LOC。
---

# Pangu 200K MINI Camera IO

## 权威资料
- 模组：`Reference_doc/DOUBLE-DVP-OV5640-1113.pdf`、`OV5640_AF_Imaging_Module_Application_Guide_(DVP_Interface).pdf`。
- MINI：`Reference_doc/mini-base管脚映射.xlsx`、`教程1 盘古100K MINI...pdf`、`MES-PG2L676-Mini Base-V1.0_PCB元件位置图.pdf`。
- 已整理：`Pango_version_project/sgm_4_path_dsh/CAMERA_MODULE_INTERFACE.md`、`constraints/camera_j26_pinmap.csv`、活动约束`constraints/camera_j26_pg2l200h.fdc`。

## 电气结论
- 模组RT9011由宿主3.3V产生1.5V(DVDD核心)和2.8V(AVDD/DOVDD/AFVCC)；**DOVDD=2.8V**，DVP输出与I2C上拉属2.8V域。旧MES50HP FPGA Bank2=3.3V；旧LVCMOS12是旧PGL50H低阈值输入技巧，不是模组1.2V供电。
- 用户已选FZ公开上板项目FDC的实际电气profile：J26全部28信号VCCIO3.3/LVCMOS33，20个data/href/vsync输入 REGISTER，pclk不register，reset/scl output DRIVE4 FAST，sda INOUT DRIVE4 FAST，无上下拉。FZ内部文档/注释称J24=2V5但实际FDC是3.3，不能据此断言2.5验证；只能吸取电气、绝不取FZ LOC。
- J26全L7，J20实际须3.3V；板上J24等跳线需核对。模组自带I2C 1.5k上拉到2.8、24MHz 3.3V XCLK、PWDN下拉；FPGA别再驱动XCLK/PWDN、别在底板加3.3上拉。RESET/SCL/SDA若3.3推挽进2.8域有过压/漏电风险（FZ据称运行过不等于规格签核）；上板验证时应示波器测VIH/过冲/漏电/启动，必要时改开漏/电平转换。
- 模组J17功耗/浪涌资料未给；J26 pin39/40 3.3V、pin2模组NC，直插供电相容但方向/pin1仍核对。

## RTL/调试经验
- 参考Liao项目仅作实板经验：直插优于飞线（飞线会列错位偏色）；OV5640 VSYNC可能多假沿，可用行包络/消隐判帧尾；缓存排空须整行/回滚避免半行错位。
- 上电：复位低有效，先保持低、电源/时钟稳定后释放，≥20ms再做SCCB初始化；模组PWDN固定低，非OV指南推荐主机可控时序，需实测冷/热启动。
- J26 LOC只取MINI官方映射，J10旧方案已废弃，不与J25/J26混用。
