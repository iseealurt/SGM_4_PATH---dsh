# 新增参考资料评估（2026-12-23 更新后复核）：远程升级源码工程

## 1. 本次实际新增且可读的资产

1. `Reference_doc/AN04002 Logos2系列FPGA远程升级应用指南_V1.4.pdf`（32页）：官方远程升级应用指南。
2. `Reference_doc/基于串口的FPGA远程升级.docx`：例程准备、sfc转换/合并、串口操作步骤。
3. `Reference_doc/命令.txt`：十六进制命令/返回码速查（原文件为GBK中文，按UTF-8读会乱码）。
4. `Reference_project/PG2L200H/remote_update_applied/`：应用位流工程，**已含完整RTL**：`rtl/remote_updata_applied_top.v`、cbb、data_ctrl、ipal、spi、uart；`prj/remote_update_applied.pds`、FDC、PLL/bitstream_ram IP、sbit/sfc/合并sfc及日志。
5. `Reference_project/PG2L200H/remote_update_golden/`：黄金回退工程，完整RTL及sbit/sfc（顶层名`remote_updata_golden_top`）。
6. `Reference_project/PG2L200H/encryption/`仍是独立的LED位流加密测试，不是远程升级。

首次看时只有教程4章节；这次源码与官方AN文档确实已补入，可以正式作为远程升级设计参考。

## 2. 官方指南与源码确认的机制

- 官方指南支持器件列表包含PG2L200H/PG2L100H/PG2L50H/PG2L25H；工具基准PDS2023.2-SP2。参考数据流为LED例程，不是本SoC。
- Master SPI配置时配置引脚由CCS控制，用户模式后重配成用户SPI，写Flash，再经`GTP_IPAL_E2`热启动；期间除热启动外IO保持。
- 双启动防变砖：合并镜像包含开关程序+跳转程序+黄金位流+应用位流；CCS用同步字`32'h0133_2D94`识别开关数据；异常掉电后上电自动加载黄金位流。支持1–3应用位流。
- 相关模块已可读：`uart_top.v`、`data_ctrl.v`/`data_process.v`/`uart_reg_ctrl.v`、`spi_top.v`/`spi_driver.v`、`ipal_ctrl.v`；应用与黄金顶层共享同一升级控制器。
- `remote_updata_applied_top.v`参数：`DEVICE`默认仍为`"PG2L100H"`；注释列PG2L200H非压缩位流8974KB/约`24'h8c4_000`。`USER_BITSTREAM1_ADDR`默认`24'h3a_0000`（4KB对齐），只是旧默认，移植须重算。官方指南PDF第24页明确给出PG2L200H位流9188552字节，4KB向上取整2244个subsector；`spi_top.v`需匹配`DEVICE`参数。
- 通信：115200-8N1是自定义二进制帧，不是本SoC ASCII协议。前缀`e7 e7 e7 e7`+地址命令；写应用位流`11/12/13`，结束`7e7e7e7e`；回读`51/52/53`；打开开关`0e 41/42/43`，热启动`04 01`；状态`55 05 01/02/04/08/10`，回读校验`55 03 01/00`；寄存器/CRC等见官方指南与命令.txt。注意本工程回读校验完成上报语义可能与教程4旧章节相反，移植时以实际RTL/应用指南为准。

## 3. 可直接复用什么、不能直接用什么

| 项 | 结论 |
|---|---|
| 完整源码可用吗 | **可参考/可移植**：golden/applied两工程与AN文档齐全；不是只有框图 |
| 能直接烧到盘古200K MINI吗 | **不能直接**。两个参考工程实际PDS器件为`PG2L100H-6-FBG676`，产物sbit=3,791,112 B；RTL `DEVICE`仍默认PG2L100H；旧FDC是100H板引脚，不能用于MINI。需要改PG2L200H、重新生成PLL/RAM IP、重做盘古MINI约束和合并sfc |
| 对PG2L200H支持是否可靠 | 官方指南明确支持PG2L200H；源码也列有PG2L200H位流大小计算。但当前旧工程产物不是PG2L200H，需要我们实际重编译/上板证据 |
| Flash容量/双片问题 | 官方例程验证Flash为Micron N25Q032（32Mbit=4MiB），单路SPI dq0/dq1、单CS；W25Q128JV需核对并可能修改spi_driver指令集。**PG2L200H单份非压缩位流9,188,552B；黄金+应用两份≈18.38MB，另加4KB开关/跳转，不可能放进单颗16MiB W25Q128**。若两颗16MiB可组成统一32MiB且主配置控制器支持跨片，两镜像容量才可能；目前参考驱动和手册未证明支持双片。不要直接假设可用 |
| 盘古MINI是哪片配置Flash | 新参考FDC来自PG2L100H旧板，且存在旧/新重复约束（最后可见cs=P18、dq0=R14、dq1=R15；与MINI U15/U9各引脚并不直接成套对应），**不能据此确定MINI U15/U9哪片是主配置**。仍须官方/实测Scan Outer Flash或PDS配置工具确认 |
| 与当前SoC运行集成 | 不能同时运行两个位流。可选路线：①黄金=维护/升级镜像，应用=SoC+升级模块；需将升级UART/SPI/IPAL与SoC UART命令/UART控制器仲裁、SPI仅在维护时驱动；②独立bootloader切换。均需新规格/资源，不是直接拷贝即可 |
| 时钟/时序 | 参考`pin_clk_in=D18`与MINI27MHz吻合，但参考sys_clk/PLL为旧100H板配置，UART分频等要按新时钟参数核对；不能直接沿用旧PLL参数/FDC全部LOC |
| 加密例程 | 与远程升级无关；不作主线，未经明确授权不操作eFuse/nky |

## 4. 建议下一步
- 远程升级可作为**独立的可选维护功能/后续里程碑**，不阻塞当前规格整机SoC及静态时序报告交付；若用户希望纳入下一版规格，应明确双片Flash配置归属和升级方案。
- 若纳入：优先复用Pango官方MIT?不，素材是厂商专有例程仅可作项目参考（版权归Pango，勿当开源再分发）；保留其升级控制器，建议保留黄金升级镜像与SoC应用映像分离，先解决PG2L200H重编译和Flash映射/容量，再谈集成。
- 当前主线仍按`SOC_SPEC v2.0`完成整机工程；本目录旧`MIGRATION...`仍以最新文件为准，可能已有其他agent继续更新，接任前核实。

## 5. Pro双片Flash引脚反推（2026-12-23再次更新手册后）

新增`教程1_硬件实验指导手册_盘古676系列100Pro+开发板.pdf`。第27–28页的QSPI表与Mini手册给出的盘古核心板双Flash球号一致：U15：CS=P18,D0=N16,D1=N17,D2=R16,D3=R17；U9：CS=F25,D0=R14,D1=R15,D2=P14,D3=N14；共用SPI_CLK=H13。故对同球号的100/200Pro和100/200Mini不能照搬对方板级其他外设，但这份核心板Flash表可用于对照。

对`remote_update_applied/prj/device_map/remote_updata_top.pcf`（最终布局实际使用的PCF）逐项核对：

| 远程升级端口 | PCF实际LOC | 手册归属 |
|---|---|---|
| `spi_cs`（OUTPUT） | P18 | **U15片选 SPI0_CS** |
| `spi_dq0`（OUTPUT） | R14 | **U9数据 SPI1_D0** |
| `spi_dq1`（INPUT） | R15 | **U9数据 SPI1_D1** |

顶层没有普通`spi_clk`端口；RTL末级实例`GTP_CFGCLK u_gtp_cfgclk(.CE_N(spi_clk_en),.CLKIN(sys_clk))`使用专用配置时钟原语，不是按上述Flash表选普通LOC的H13。旧FDC里还有被注释/覆盖的重复定义（如旧`spi_clk U6`、旧`spi_dq0 P22`），最终PCF以R14为准。

**结论：不能仅凭该升级工程确定一个物理Flash。** 片选落在U15，而仅有的两条数据线落在U9；没有一个手册列的Flash同时使用{P18,R14,R15}这组脚。若实际核心板确实按新增手册接线，则该参考PCF对盘古双片板是混用/不匹配的，可能来自旧单Flash板或移植不完整；不能因它能在PG2L100H下生成.sbit就认为该引脚组合在盘古MINI/Pro上有效。也不能据此判断是U9还是U15作为主配置Flash。需以官方配置启动模式/CS定义、PDS Flash扫描或原理图为准；若要在Mini上跑该工程，必须先从PDS硬件参考工程取得与盘古核心板完全匹配的SPI_CS/DQ约束并核对GTP_CFGCLK（时钟不由普通FDC指定），且解决双片Flash容量/映射问题。

## 6. Logos2官方配置用户指南给出的关键答案（最新全套手册）

新增`UG040005_Logos2系列FPGA配置（configuration）用户指南_V1.3.pdf`（76页）后，可根据硬件接线确定两片Flash的配置角色，而不再只是“未知哪片”。关键依据：

- §2.2 Master SPI（PDF p19–22）：配置支持1/2/4/**8-bit**，位宽由位流开头模式设置决定；上电/RSTN低脉冲后CCS从地址0读Flash，开始用fast-read X1，识别位流模式指令后切换到位宽；全部取完才释放CS。
- 表2-6及图2-9（PDF p20/22）：**X8时`D[3:0]`接第一片Flash数据，`D[7:4]`接第二片Flash数据；`FCS_N`选第一片，`FCS2_N`选第二片。** 两片在配置阶段共同参与一个X8位流，而非只能二选一。
- 盘古MINI/Pro核心板手册的桥接信号正好对应这套双片X8拓扑：两片共用`SPI_CLK=H13`；第一片U15的数据`SPI0_D0..D3=N16/N17/R16/R17`、片选`SPI0_CS=P18`；第二片U9的数据`SPI1_D0..D3=R14/R15/P14/N14`、片选`SPI1_CS=F25`。即U15是主/第一位宽Flash（FCS_N/D0..D3），U9是第二片（FCS2_N/D4..D7）。手册写“两片Flash主要用于存储FPGA配置文件”和“最高支持8bit模式”与双片X8一致。
- 因而**正常固化/启动时应把两片视为一个由CCS交织读取的32MiB X8配置Flash组**，不能把U9随意当成独立用户参数Flash；之前仅凭两个片选不确定谁固化的问题，由官方X8协议和板级接线可判定为“两片共同承载配置位流”。但每个Flash内部的字节交织/奇偶映射、PDS生成的sbit应采用X4还是X8、两块是否焊成同一X8 pair仍需以实际生成的位流配置和PDS烧录工具/实测确认；本结论是硬件/协议级，不是已完成上板读取。
- Master SPI配置速率§3.6（p53）：CFG_CLK可配，默认2.99MHz，低速最大15.38MHz，高速最大40MHz；参考工程用的`master_configuration_clock_frequency=40M`与之相符。
- §3.7多启动（p54–57）：Flash至少能存2套位流，位流0黄金/应用在地址0，其他为应用；配置ID/CRC/看门狗/认证等错误可回退。应用初始化可在黄金位流内嵌热启动；热启动从IRSTADRR/IRSTCTRLR指定起始地址。该机制是官方支持的防变砖基础，但本Mini双片X8的32MiB组合位流打包/写Flash流程仍需用支持双片X8的PDS工具流程验证，不能假设单CS远程升级例程可直接适用。
- 官方远程指南AN04002验证用Flash为单颗N25Q032（4MiB）、参考驱动单CS/dq0,dq1；没有发现其明确证明支持X8双Flash成对更新。盘古双片X8黄金+应用两份PG2L200H位流约18.4MB，容量上32MiB足够，但更新时需保持两片交织内容一致，升级算法/打包工具必须支持X8；当前remote_update_applied只驱动单组CS/DQ，不能直接用于该双片X8板。

**更新后的可执行结论：** 盘古MINI两片W25Q128是共同配置存储（双片X8）的可能性有官方协议+板级引脚强证据，默认不应把任一片划为可靠用户Flash来存LUT。要让用户逻辑同时读写同一组配置引脚还需验证是否支持运行期访问及是否与CCS交织方式兼容；更稳妥的是向厂商确认/查全板原理图。远程升级若用于双片X8，应采用支持双片交织更新的官方方案而非当前单SPI例程。
