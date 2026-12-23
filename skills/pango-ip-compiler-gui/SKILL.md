---
name: pango-ip-compiler-gui
description: 在PDS 2025.2中安装/解包用户提供的Pango IP归档并用桌面自动化GUI正确定制生成IP，避免旧父目录实例冲突与CLI自动化崩溃。
---

# Pango IP Compiler GUI

## 何时使用
需要生成/重生成HMIC_S、PLL、RAM等Pango IP，且命令行`ip_generate`对旧IDF崩溃或`ip_compiler -pre`的`ui::setValue`报e_run_error。GUI定制是最可靠路径。

## 已验证流程（HMIC_S v1.16a）
1. 用户可能提供`.iar`。`ip_tar.exe -x archive.iar -to dest`实测会按当前工作目录解出`ip/system_ip/...`（`-to`行为不一定如预期）；放到独立工作目录并检查`ui.tcl/index.xml`版本。原归档保留不改。
2. **生成目录必须在全新、无其他IP实例的父目录**，否则弹“Found existing IP instance in parent directory”。例：`C:\pangu_ip_std_gui`。不要在旧参考工程父目录生成。
3. 用`Start-Process ip_compiler.exe -ArgumentList "-c -m <解包模型目录> -i <新目录\instance.idf> -family Logos2 -device PG2L200H -pack FBB676 -speed -6 -n <name>" -WorkingDirectory <全新目录>`启动，`cwd`同理不要含旧IP实例；工具启动约几秒后窗口出现。
4. 用`cua_run_code`（先读computer-use技能）：`cua.getCapabilities/getApp/getWindows`取得`Customize IP`窗口；`getAccessibilityTree/getScreenshot`观察。Qt下拉框用element-targeted click聚焦后`w.pressKey('Down')`或`setValue`设置Spinner；坐标基于返回截图像素。选择有修改后窗口标题带`*`。
5. HMIC标准AXI设置：Operating Mode `Controller + PHY` →出现Standard/Simplified单选项，选Standard（最终`define.vh`只有`AXI_STANDARD_EN`无`AXI_REDUCED_EN`）。Width32、Clock125、Desired1000，检查Summary显示Actual1000。
6. 引脚：在Step3启用`Enable fdc file select`，点Browse用文件对话框输入既有板级FDC路径并Open；自动按FDC填充bank/group。生成后核对生成`pnr/ddr_test.fdc` LOC与参考板FDC一致。注意FDC会把非DDR端口也带入，用于别的顶层时要裁剪。
7. 点击Generate→确认Question“data will be saved before Generate”OK→等待输出窗口`Done: 0 error(s), 0 warning(s)`。用`Window.Close`关闭进程，不在后台留GUI。

## 失败尝试（勿重走）
- 手工改旧v1.10 IDF配合新模型`ip_generate -re-custom`会崩溃(0xC0000005)；旧IDF缺v1.16a新参数/端口。
- `-pre script`调`ui::setValue`在预加载阶段不可用/报e_run_error；`ip::setValue`也无效。需要脚本化优先用GUI自动化或生成后的有效工程。
- 生成的标准IP顶层是带`ifdef`多接口，需看`define.vh`/实际宏确定端口。`ddr3_std`包含`./define.vh`相对include，注意编译cwd/include路径。
- 本机默认IP库只有旧HMIC（无Standard），但用户归档可经`-m`指定模型。

## PLL v1.8（2025.2）已验证的命令行配方（2026-12-22）
参考工程 `bringup_reference/ipcore/pll` 是 PLL v1.3 的旧 IDF；PDS 2025.2 自带 Logos2 PLL 模型是
`D:\pango\PDS_2025.2-ads\ip\module_ip\ipm2l_flex_pll\ipm2l_flex_pll_eval\ipm2l_pll`（v1.8 / id 041001）。
直接 `-re-custom` 旧 IDF 会报 `Cannot find PLL (1.3)`，只加 `-m` 会报 `IP model ID mismatched`。
可行做法：
1. 找一个由 2025.2 生成过的 v1.8 PLL IDF 模板（如 `E:\FPGA OBJ\Double_camera_system\ipcore\PLL\PLL.idf`），
   把 header 的 `<id>` 改为 `041001`、`family=Logos2`、`device=PG2L200H`、`package=FBB676`、`speedgrade=-6`。
2. 改写 XML 参数（注意别把 PowerShell 函数的 `Write-Output` 混进字符串）：
   `CLKIN_FREQ`、`CLKIN_FREQ_basicPage`、`CLKOUT0/1_REQ_FREQ_basicPage`，以及 enable 位；保存为无 BOM UTF-8。
3. 在全新目录运行：
   `ip_generate.exe -i <idf> -m <上述模型目录> -re-custom -family Logos2 -device PG2L200H -pack FBB676 -speed -6`
   （需要 `-m`，否则报找不到 PLL 1.8）。成功输出 `Done: 0 error(s), 0 warning(s)`（SSC_FREQ 默认值 warning 可忽略），
   生成 `<instance>.v`（module 名跟随 IDF 的 `<instance>`，默认 `PLL`）。
4. 回读 IDF 里 `CLKOUT0_FREQ`/`CLKOUT1_FREQ` 核对生成器实际回填的频率；两个 PLL 同工程时记得把
   `module PLL` 改成不同名字，否则模块重名。
已验证参数：125 MHz→100/62.5（M=2,I=5,O0=10,O1=16）；27 MHz→148.5/742.5（M=2,I=1,O0=5,O1=1, RATIOF=13.75）。
产物在 `hw/soc/ip/soc_pll_sys`、`hw/soc/ip/soc_pll_disp`，原始生成目录 `hw/soc/ip_try`。
