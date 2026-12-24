---
name: remote-upgrade-flash-provisioning
description: 盘古200K MINI/Pro固化、位流打包、SCBV和双启动远程升级的已核实约束；避免把两片X8配置Flash当普通用户盘或直接把单SPI升级例程用于双片板。
---

# 双QSPI固化与远程升级约束

资料：`Reference_doc/UG040005_Logos2系列FPGA配置（configuration）用户指南_V1.3.pdf`、`AN04002 Logos2系列FPGA远程升级应用指南_V1.4.pdf`、`REMOTE_UPGRADE_REVIEW.md`（项目目录）、板卡硬件手册。不要只凭PDS能生成sbit就认定目标Flash/烧录正确。

## 盘古MINI/Pro核心板：两片共同配置
- U15/U9均W25Q128JV兼容，各16MiB共32MiB，共用SPI_CLK=H13。
- U15：CS=P18、D0..D3=N16/N17/R16/R17；U9：CS=F25、D0..D3=R14/R15/P14/N14。
- UG040005 §2.2：Master SPI x8第一片`FCS_N`+`D[3:0]`，第二片`FCS2_N`+`D[7:4]`；两片共同承载一个X8位流。引脚与板卡表吻合，**默认按两片X8配置组处理，不把任一片当可靠独立用户Flash**。每个flash内部字节交织、PDS bitstream Width选项、是否x8固化需PDS工具/实测确认。
- Master SPI支持x1/x2/x4/x8，位宽由bitstream头模式指令选择，上电先fast-read x1再从地址0读；默认CFG_CLK2.99MHz，低速≤15.38、高速≤40MHz。不要把GPIO模拟配置时序混入用户逻辑运行。

## 位流/烧录
- PDS GUI/Console Configuration可用`.sbit`；Flash固化需按实际Flash型号转`.sfc`并Scan Outer Flash/Program（`05_FPGA&CPLD的下载与固化`）。不烧录除非用户明确授权；先只读扫描/核对。
- Generate Bitstream的`Bitstream-2001 SCBV has not been set...`警告：烧录前须按实际PCB查配置页的SCBV选项设置后重新生成，不知道值不要乱填，也不能忽略宣称签核。
- PG2L200H单份非压缩sbit约9,188,552B；黄金+应用两份≈18.4MB，单颗16MiB放不下，两片组合32MiB容量才可能。PDS/工具是否支持双片X8 Multi Boot打包必须验证，不要把单颗.sfc经验直接套用。

## 远程升级工程可用范围
- AN04002支持PG2L200H；`Reference_project/PG2L200H/remote_update_{applied,golden}`含完整RTL（uart/data_ctrl/spi_top/ipal_ctrl），但旧PDS产物是PG2L100H(FBG676)、默认DEVICE=PG2L100H、sbit3.79MB，不能直接用于MINI。需改DEVICE="PG2L200H"、4KB对齐重算USER_BITSTREAM地址、重生成PLL/RAM IP、重做MINI约束和打包。
- 协议为自定义二进制帧（`e7 e7 e7 e7 + addr/cmd`，写应用`11/12/13`，结束`7e7e7e7e`，状态`55 05 xx`，CRC/开关/热启动等），不要与SoC ASCII UART命令混用；需独立维护通道/UART仲裁。
- 参考驱动单CS/dq0,dq1、AN验证Flash为单颗N25Q032；不证明支持盘古双片X8交织写。用于Mini必须成对/交织更新两片，否则可能只改一半位流。应用远程升级前先解决双片打包/Flash驱动。
- 官方配置指南§3.7支持Multi Boot黄金回退(CRC/ID/看门狗/认证失败)，应用可内嵌热启动；这是后续可选维护功能，不阻塞当前SoC静态交付。未经确认不要把远程升级固件写入配置Flash。
