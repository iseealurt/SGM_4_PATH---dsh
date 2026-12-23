# DOUBLE_DVP_OV5640 摄像头模组接口与电平分析

依据新增资料：

- [DOUBLE-DVP-OV5640-1113.pdf](../Reference_doc/DOUBLE-DVP-OV5640-1113.pdf)，单页原理图。
- [OV5640_AF_Imaging_Module_Application_Guide_(DVP_Interface).pdf](../Reference_doc/OV5640_AF_Imaging_Module_Application_Guide_(DVP_Interface).pdf)，OV5640 模组应用指南，重点为第5–8页（硬件设计与供电/IO电平）、第10页起（上电时序）。

结论：**两路 OV5640 的数字IO电源 DOVDD 实为 2.8 V，不是3.3 V，也不是1.2 V。** 旧 MES50HP 是“FPGA Bank2由3.3 V供电、接收摄像头2.8 V DVP信号”的混合电压接口。

## 1. 模组40pin宿主接口 J17

原理图中宿主接口为 `J17 / PH2.54_40`：

- Pin1：GND；
- Pin2：未接网络（悬空/NC）；
- Pin3–36：28路相机信号与6路未用信号，逐脚与 MES50HP 40pin相机定义一致；
- Pin37、Pin38：GND；
- Pin39、Pin40：A3V3_3000MA（模组3.3 V输入电源）。

与盘古200K MINI **J26** 座对应关系：J26 pin1 GND、pin2 A5V0、pin3–36 GPIO、pin37/38 GND、pin39/40 A3V3。模组仅从pin39/40取3.3 V、pin2未接，因此按同号插到J26时供电路径相容；pin2上的5 V在模组端没有负载。信号脚序继续使用 [J26映射表](constraints/camera_j26_pinmap.csv)。

## 2. 模组供电树（原理图实测读图）

每路相机各用一片 `RT9011` 双路LDO（CAM1为U4，CAM2为U6）：

- LDO输入 `VIN`：来自宿主40pin的 `A3V3_3000MA`（3.3 V）；
- `EN1`、`EN2`：经10 kΩ（R26/R31）上拉到A3V3，3.3 V上电即使能；宿主没有PWDN控制线；
- 输出 `CAMx_1V5`：给传感器数字核心 `DVDD`；
- 输出 `CAMx_2V8`：给模拟、数字IO与自动对焦电源。

0 Ω连接关系（两路对称）：

| 摄像头电源脚 | CAM1连接 | CAM2连接 | 实际电压 |
|---|---|---|---:|
| AVDD（传感器模拟） | CAM1_2V8 经 R25 0Ω → CAM1_AVDD | CAM2_2V8 经 R30 0Ω → CAM2_AVDD | **2.8 V** |
| DVDD（数字核心） | CAM1_1V5 经 R28 0Ω → CAM1_DVDD | CAM2_1V5 经 R33 0Ω → CAM2_DVDD | **1.5 V** |
| DOVDD（数字IO电源） | CAM1_2V8 经 R27 0Ω → CAM1_DOVDD | CAM2_2V8 经 R32 0Ω → CAM2_DOVDD | **2.8 V** |
| AFVCC（自动对焦） | CAM1_2V8 经 R29 0Ω → CAM1_AFVCC | CAM2_2V8 经 R34 0Ω → CAM2_AFVCC | **2.8 V** |

因此 **1.5 V 只供 OV5640 内部数字核心 DVDD，不是 DVP 接口电平**。接口输出缓冲由DOVDD供电，故 DVP 输出属于2.8 V CMOS domain。

OV5640应用指南核对：

- 第5页：DOVDD是传感器数字IO电源，范围1.7–3.0 V，参考设计建议1.8 V；AVDD推荐2.8 V；DVDD为1.5 V±5%。
- 第8页 §2.2.3：“主机使用2.8 V IO、OV5640使用2.8 V IO”——OV5640支持2.8 V IO；此时1.5 V DVDD必须由外部供电。本模组的RT9011与0 Ω连接正好实现了该方案。

## 3. 模组上的控制、时钟与上拉

- **DVP输出**：每路的 `D[7:0]`、`PCLK`、`HREF`、`VSYNC` 由OV5640输出，DOVDD=2.8 V；两路分别输出，不能把同一组FPGA引脚同时接两路输出。
- **SCCB/I2C**：两路独立总线。CAM1的 `CAM1_SDA`、`CAM1_SCL` 分别经 R1、R2（均1.5 kΩ）上拉到 `CAM1_2V8`；CAM2的 `CAM2_SDA`、`CAM2_SCL` 分别经 R3、R4（1.5 kΩ）上拉到 `CAM2_2V8`。所以**总线空闲高电平是2.8 V**，总线是开漏结构，主机只能拉低或释放。
- **PWDN**：模组内 `CAM1_PWDN` 经 R6 4.7 kΩ下拉到GND，`CAM2_PWDN` 经 R5 4.7 kΩ下拉到GND；两路不处于待机，且宿主40pin没有PWDN信号。
- **RESETB**：`CAM1_REST`、`CAM2_REST` 从宿主pin12/pin35进入，直接接传感器FPC pin6，低有效。模组板上没有电平转换器；OV5640资料说明RESETB内部上拉到自身DOVDD，不能输入高于其IO电源较多的信号。
- **XCLK**：模组自带U27 `24.00 MHz`有源晶振，VDD由A3V3经L68磁珠供电，输出共用 `XCLK` 送两颗传感器；不是FPGA提供XCLK。其供电为3.3 V轨，属于模组既有设计（FPGA侧只读，无需驱动）。
- **FPC接口**：J4/J5为24pin FPC，两路独立。FPC与OV5640之间没有串接电平转换芯片或方向缓冲；DVP/I2C电平由传感器自身DOVDD与板上上拉决定。

## 4. 为什么旧 MES50HP FDC 这样写

综合 MES50HP核心板与模组原理图：

- MES50HP的28个相机球全部在 **Bank B2**；默认 `VCCIO_2` 经L4接A3V3=**3.3 V**。
- 模组DVP输出和I2C上拉为 **2.8 V**；模组不是3.3 V IO，也不是1.2 V IO。
- 旧PGL50H FDC因此把相机引脚所在Bank写成 `PAP_IO_VCCIO=3.3`，同时把 `din[7:0]` 的输入缓冲选为 `LVCMOS12`；pclk/href/vref/I2C选择 `LVCMOS33`。旧PDS确实接受了该组合并生成比特流。
- 这解释了表面矛盾：**VCCIO=3.3 V 是FPGA侧供电，DOVDD=2.8 V 是摄像头侧信号幅度；LVCMOS12是旧PGL50H输入缓冲的低阈值选项，不是模组1.2 V供电。**

注：旧PGL50H为何只对数据输入选低阈值、时钟/同步仍用LVCMOS33，原资料无设计说明；能生成比特流不等于已满足所有交流/直流裕量。新设计不应把该旧器件选项当作跨器件通用配置。

## 5. 对 PG2L200H / 盘古MINI J26 的直接影响

PG2L200H的J26全部在L7 Bank。官方Logos2器件数据要求：LVCMOS33对应VCCIO3.3 V；LVCMOS12对应1.2 V；盘古MINI资料给L7的选择是3.3 V或VADJ 2.5/1.8 V，没有1.2 V。因此：

1. **不能再使用字面 `VCCIO=3.3 + LVCMOS12` 数据配置**；之前的字面候选FDC仅作历史记录，不应上板。
2. 3.3 V是现有J20选项中最接近且高于模组2.8 V DOVDD的FPGA Bank电压。摄像头→FPGA的DVP输入建议先按 `LVCMOS33 / VCCIO=3.3 V` 处理，并需用PG2L200H实际的VIH/时序数据核验2.8 V高电平裕量；若需要更低阈值的高速输入选项（如器件支持的其它3.3 V兼容输入标准），必须先查PG2L200H数据手册并经PDS时序/静态检查，不能沿用旧LVCMOS12。
3. FPGA→摄像头的I2C SCL/SDA必须只驱动低或高阻（开漏），高电平由模组1.5 kΩ上拉到2.8 V，不能推挽输出3.3 V。旧MES PCF标成LVCMOS33不代表可以输出3.3 V高。
4. 复位 `cmr_x_rst` 建议同样采用**开漏拉低、释放后由传感器内部上拉到2.8 V**，或增加2.8 V电平转换/确认OV5640 RESETB可承受。不能让新FPGA以3.3 V推挽长期驱动该2.8 V IO脚。旧参考的复位直接由3.3 V FPGA输出，是历史设计做法，新板应审慎处理。
5. PWDN模组已硬件下拉、XCLK模组自带3.3 V 24 MHz晶振，不需要也不应再分配FPGA引脚驱动它们；若XCLK幅度/时序需确认，应示波器量测FPC pin13。
6. 模组从J26 pin39/40取3.3 V，转出1.5/2.8 V给传感器；J26 pin2的5 V在模组J17 pin2悬空。上电前仍应核对排线方向/1脚和J20的3.3 V设置。

**用户决定（2026-12-22）：** 按公开上板项目FZ的电气配置执行。已生成实际使用的 [J26相机约束 camera_j26_pg2l200h.fdc](constraints/camera_j26_pg2l200h.fdc)：J26统一VCCIO3.3 V、LVCMOS33；DVP数据和HREF/VSYNC使用IO输入寄存器，PCLK为时钟输入；RESET/SCL为DRIVE4/FAST输出，SDA为INOUT/DRIVE4/FAST；全部不加内部上下拉。FZ的引脚位置完全未采用，位置全部来自本工程盘古MINI J26映射。旧MES字面LVCMOS12候选仅保留历史，不参与构建。

### 5.1 PG2L200H公开实板项目的FDC电气取值（只借鉴电气，不取引脚）

核对了用户指定的 GitHub 工程 [FZ-XiaoXi/DoubleCameraPG2L200H 的 double_cam_sys.fdc](https://github.com/FZ-XiaoXi/DoubleCameraPG2L200H/blob/main/DoubleCameraProj/constraint/double_cam_sys.fdc) 当前 `main` 内容。该项目 README/work.md 自述在另一块 PG2L200H 板（盘古200Pro+，非我们的MINI）上实拍运行；以下只摘录其**IO属性**，不引用任何 `PAP_IO_LOC` 或引脚分配：

| 信号类别（两路相机共28个端口） | FDC中实际方向 | VCCIO | IOSTANDARD | 其他电气属性 |
|---|---|---|---:|---|
| DVP `data[7:0]`、`vsync`、`href`（20个输入） | INPUT | **3.3 V** | **LVCMOS33** | `PAP_IO_REGISTER=TRUE`，`NONE=TRUE` |
| DVP `pclk`（2个输入） | INPUT | **3.3 V** | **LVCMOS33** | `NONE=TRUE`，未设置输入寄存器属性 |
| `reset`、`scl`（4个输出） | OUTPUT | **3.3 V** | **LVCMOS33** | `DRIVE=4`、`SLEW=FAST`、`NONE=TRUE` |
| `sda`（2个双向） | INOUT | **3.3 V** | **LVCMOS33** | `DRIVE=4`、`SLEW=FAST`、`NONE=TRUE` |

该文件另有两条相机输入时钟定义：`cmos1_pclk`、`cmos2_pclk` 均 `-period 10.000 ns -waveform {0 5}`（即按100 MHz从严约束，注释称实测PCLK约84 MHz），并把两路PCLK及系统/视频/DDR时钟放入不同异步组。它没有 `set_input_delay`/`set_output_delay`，也没有任何相机端口 `PAP_IO_OPEN_DRAIN/PULLUP/PULLDOWN` 属性；因此该FDC只能证明作者板上采用的**Bank电压/IOSTANDARD/驱动/输入寄存器**取值，不能当作完整I/O时序签核模板。

这组实际FDC取值强烈支持新板采用 `VCCIO=3.3 V + LVCMOS33`：包括DVP数据在内的全部相机引脚都是LVCMOS33，没有使用旧MES的LVCMOS12，也没有VCCIO=2.5的实际属性。它同时给出一个需保持工程判断的事实：该作者RTL把SCL和RESET作为3.3 V推挽输出，并把SDA做成三态/开漏。即“3.3 V推挽接2.8 V模组”在该作者板上据称运行过，但不代表符合OV5640推荐的最大IO条件。我们的设计仍应优先SCL/SDA/RESET开漏或电平转换，除非模组/传感器供应商明确允许3.3 V推挽并接受漏电/可靠性风险。

**注意该仓库内部矛盾：** FDC注释和`work.md`写“J20->ADJ, J24->2V5 / 2.5 V VADJ以匹配OV5640”，但FDC每个相机端口的实际`PAP_IO_VCCIO`全部是3.3，`work.md`也没有提供独立量测记录。故无法仅凭仓库文字确认最终板上跳线和FDC到底哪个是最后版本；不能把“2.5 V已验证”当结论。可以确定的是其提交的FDC电气标准是3.3 V/LVCMOS33，且我们若采用该组合需在盘古MINI J20/L7上自行核对并实测。用户已选择按FDC的实际电气取值实施；对2.8 V模组仍保留前述开漏/电平风险作为上板验证项，不把“其他项目推挽运行过”扩大为所有条件下器件均合规的结论。

## 6. 还需核验的外围电气项目

原理图能确定电源轨和拓扑，但以下项目不能仅凭原理图宣布“全部无误”：

| 项目 | 当前判断 | 需要的确认/处理 |
|---|---|---|
| 模组 DVP 输出高电平 | DOVDD=2.8 V，输出摆幅预计接近2.8 V | 示波器实测两路PCLK/DATA高电平、过冲/振铃；向Pango确认PG2L200H `LVCMOS33` 在3.3 V Bank下的实际VIH/VIL与2.8 V信号的时序裕量。所附OV指南没有DC VIH/VOH表，不能只凭原理图给出数值保证 |
| FPGA→模组 RESET | 模组无缓冲；FPGA Bank3.3推挽高电平会高于传感器DOVDD2.8 | 新设计采用开漏拉低/释放，或加电平转换；释放后靠传感器内部上拉到2.8 V。若必须由3.3 V推挽驱动，应先向模组/OV确认RESETB是否允许3.3 V及漏电影响 |
| I2C/SCCB | 模组板上已有1.5 kΩ上拉到2.8 V（指南一般建议5.1 kΩ；1.5 kΩ更强上拉） | FPGA只做开漏、不加3.3 V上拉，不在底板再并额外上拉。核对模组是否已装R1–R4；用示波器确认上升时间及低电平 |
| 模组 XCLK | 模组U27由A3V3_3000MA供电，3.3 V CMOS输出直接送OV5640 XCLK；FPGA不驱动 | 这是模组自身设计的3.3→2.8域；测量XCLK实际VOH/过冲，确认长期可靠性。不要因新FPGA有额外时钟输出而重复驱动XCLK |
| PWDN/上电时序 | 两片OV5640的PWDN在模组内固定4.7 kΩ下拉，LDO EN随3.3 V上电；FPGA没有PWDN控制 | OV指南第10页推荐上电时先PWDN高、复位低，等待DOVDD/AVDD稳定后再释放；该模组未采用该推荐PWDN时序。旧板能用不代表新板所有上下电时序都自动满足。需按IO指南给复位释放余量并在整机上下电时实测图像启动/重枚举；若异常需控制1.5/2.8 V LDO使能或模组改版，不能只靠SCCB软件复位 |
| 3.3 V供电能力/功耗 | 模组从J26 pin39/40取3.3 V，LDO转1.5/2.8 V供两颗传感器、LDO与24 MHz晶振；资料未给本模组的实测总电流 | 查盘古MINI A3V3跳线/走线/稳压器限流，实测两路工作、待机及上电浪涌电流。不要用旧模组网络名“3000MA”推断新板每针可随意供3 A |
| L7/J20实际跳线 | 方案依赖L7=3.3 V | 上电前量J20/L7供电及J24；若误为VADJ 1.8/2.5 V，信号与Bank电压均不符 |
| 40pin直插方向/接触 | J17与J26信号、电源脚号相符；模块pin2未接 | 核对连接器凸起/排线方向、pin1丝印、5 V是否确实只到模组pin2空脚；确认J26 pin39/40与GND接触可靠，避免反插和压降 |
| 复位/初始化软件时序 | 旧MES将复位作为3.3 V输出并最终拉高；新设计开漏极性需保持低有效 | FPGA配置完成前引脚状态、复位保持时间、释放后≥20 ms才SCCB初始化；两路复位可独立或同步，需与模块上电配合验证 |

因此当前可确定的是：**DOVDD=2.8 V、DVDD=1.5 V、LDO输入3.3 V、I2C上拉2.8 V**；尚未实测的是2.8 V信号进入PG2L200H 3.3 V Bank的直流/交流裕量、模组总电流/浪涌、RESETB过压风险、模组XCLK 3.3 V摆幅以及PWDN固定低与OV推荐上电时序的差异。上述不能声称已经全部签核无误。
