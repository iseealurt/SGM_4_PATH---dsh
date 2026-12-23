---
name: sgm-d64-baseline
description: 选择和集成SGM计算核时的D64四路径原版基线、实际RTL/黄金/接口差异，以及PG2L200H独立评估数据和性能注意事项。
---

# SGM D64 Four-Path Baseline

## 决策
用户确认直接采用既有四路径D=64原版：`MAX_MATCH_DEPTH_WIDTH=6`,`D=64`。绝不恢复D32/两路径/新`sgm_2path_ref`。数值回归用既有四路径MATLAB/RTL（冻结Census24bit 5x5、P1=3,P2=24,INVALID48,四路径Lr0..Lr3,Q12.4后端、subpixel+fill默认等）。既有D64位精确记录见`pango/README.md`/docs；当前静态交付不要求重跑功能仿真。

## 实际代码与差异
- 原始参考根`RTL/sgm_top.sv`默认参数5但可设6，带AXI4-Full64+Lite和`sgm_axi_slave`；未在PG2L200H签核。不要以为默认就是D64。
- 已部署优化支线`pango/rtl/sgm_axil_top.sv`默认D64，只有AXI-Lite逐像素流（DATA_IN写16bit pixel pair，DATA_OUT_LO/HI读64bit）；这是当前PG2L200H已评估的实际核。
- 新评估副本`Pango_version_project/sgm_4_path_dsh/hw/sgm_d64/rtl`复制自pango，未改算法；工程`hw/sgm_d64/build/sgm_d64_pg2l200h_eval.pds`，构建脚本`build/build_d64_eval.tcl`，日志/报告同目录。该顶层92个逻辑I/O无板级LOC，`gen_bit_stream`有意失败89个未约束端口；不可下板。
- 综合资源：LUT22294/159800, FF11017/319600, DRM72.5/415, APM2/740；已布局布线、routing34142/34142、时序`All Constraints Met`：aclk100MHz estimated107.2731 WNS+0.678；sgm_clk62.5 estimated69.7107 WNS+1.655，hold WHS+0.154/+0.137。只证明独立核，不是整机Fmax。
- 实际部署CSR见`pango/README.md`和RTL：CTRL0x00 [0]START[1]ABORT[2]clearDONE；CONF0x04；STATUS0x08 [0]BUSY[1]DONE sticky[2]OUT_WORD_VALID[15:8]ERR；DATA_IN0x0C；DATA_OUT_LO0x10/HI0x14读HI释放；CAP0/1/VERSION。旧spec Full寄存器映射已废弃。
- 旧PG2L50H实测AXI-Lite流33.54fps、Fmax余量是参考不是PG2L200H整机保证。吞吐要按AXI-Lite访问节拍/背压做DMA，不可假定每周期一像素。
