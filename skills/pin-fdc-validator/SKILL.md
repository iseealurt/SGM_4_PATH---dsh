---
name: pin-fdc-validator
description: 用只读Python脚本自查PG2L200H soc_top与相机J26 FDC的重复LOC、缺失LOC/VCCIO/IOSTANDARD、CSV与FDC不一致及顶层端口覆盖；含用法、输出解释、退出码、实测结果与局限。
---

# pin-fdc-validator — 约束文件只读自查

## 何时使用
改相机 J26 引脚/FDC、改 `soc_top` 顶层端口、复制/裁剪例程或生成 IP 的 FDC 时，先做一次廉价自查；也可在 PnR 报 `ConstraintEditor-0046`/`0099` 之前预检。**只读**：不修改任何 FDC/CSV/RTL；不是 PDS ConstraintEditor 或 PnR 的替代。

## 脚本
`hw/soc/tools/pin_fdc_validator.py`（项目根下；纯标准库，Python 3.9+，Windows/Linux 均可）。默认从脚本位置自动定位 workspace root（含 `Pango_version_project/` 与 `pango/`），也可 `--root` 指定 workspace root 或项目根。

## 用法
```powershell
# 在项目根 Pango_version_project\sgm_4_path_dsh 下（或任意 cwd 用绝对路径）：
C:\Users\iseealurt\AppData\Local\Programs\Python\Python39\python.exe hw\soc\tools\pin_fdc_validator.py
python hw\soc\tools\pin_fdc_validator.py --json
# 指定根（workspace root 或 project root 都可以）：
python hw\soc\tools\pin_fdc_validator.py --root "E:\FPGA OBJ\SGM_4_PATH - dsh"
python hw\soc\tools\pin_fdc_validator.py --root "E:\FPGA OBJ\SGM_4_PATH - dsh\Pango_version_project\sgm_4_path_dsh"
```
`--json` 只输出 JSON（ASCII 转义，便于 Windows 控制台/管道解析）。输入自动查找，缺失只记 warning：
- `Pango_version_project/sgm_4_path_dsh/hw/soc/constraints/soc_top_pg2l200h.fdc`
- `Pango_version_project/sgm_4_path_dsh/constraints/camera_j26_pg2l200h.fdc`（也查 `hw/soc/constraints/`；当前实际在 `constraints/`）与 `constraints/camera_j26_pinmap.csv`
- `hw/soc/rtl/soc_top.sv`（仅顶层 ANSI 端口列表，用于覆盖核对）
- 可选 `pango/constraint/sgm_axil_62m5_pins.fdc`（PG2L50H-FBG484 的另一 profile，只单独自查，不并入 PG2L200H LOC 冲突判断——两者有 23 个同名 pin 纯属不同器件/封装）

## 检查内容
1. 解析 `define_attribute {p:PORT} {PAP_IO_LOC} {PIN}` 等；`PAP_IO_LOC`：
   - 同一 pin 被多个不同 port 使用（单文件内 + `soc_top` 与 `camera` 两个项目 FDC 合并）→ **error**；
   - 同一 port 有多个不同 LOC → **error**；
   - 同 port 同 LOC 重复声明 → warning。
2. 相机 28 脚（期望来自 CSV 中 `direction in input/output/inout` 且有 `pg2l200h_loc` 的行）逐项检查 `PAP_IO_LOC`、`PAP_IO_VCCIO`、`PAP_IO_STANDARD`、`PAP_IO_DIRECTION` 缺失，输出 VCCIO / IOSTANDARD / 方向分布；FDC 多出 CSV 未列的信号 → warning。
3. CSV vs FDC：比对 `pg2l200h_loc`（大小写不敏感）和 `direction`，不一致 → warning；CSV 中重复 pin → error；CSV 有而 FDC 缺 LOC → warning。
4. 顶层端口：从 `soc_top.sv` 的 `module soc_top (...)` ANSI 头展开总线（如 `cmr_1_din[7:0]` → 8 个），与两个项目 FDC 的端口集合比对：缺 LOC / VCCIO / IOSTANDARD → warning；FDC 端口不在 top → warning。
5. 可选 pango FDC：单独查文件内重复 pin / port 多 LOC、缺 VCCIO / IOSTANDARD；不查 direction（该文件没有 `PAP_IO_DIRECTION`）。

## 退出码与输出解释
| 退出码 | 含义 |
|---|---|
| `0` | 检查跑完，未发现硬 LOC 冲突；**warning 允许存在**（文件缺失、解析不完整、缺属性、CSV 不一致等都只是 warning，不改变退出码） |
| `1` | 明确 LOC 冲突：一个 pin 分配给多个 port，或一个 port 有多个 pin（含 CSV 重复 pin） |
| `2` | 命令行用法错误（argparse） |

文本输出分区：`[FILES]`、`[LOC CONFLICTS]`、`[CAMERA J26]`、`[TOP PORTS]`、`[AUX PANGO FDC]`、`[WARNINGS]`、`[ERRORS]`、`RESULT`；`--json` 含全部字段（`loc_conflicts.pin_conflicts/port_conflicts`、`camera.*`、`top.*`、`aux.*`、`warnings`、`errors`、`result`）。
**退出 0 ≠ “约束已被 PDS 认可”**：只是没有发现本脚本能判定的硬冲突；warnings 要逐条看。最终签核仍以 PDS ConstraintEditor / `report_timing` / PnR 日志为准。

## 实测（2026-12-24，Python 3.9.10）
当前工作区输入全部通过：
```
soc_top  Pango_version_project/sgm_4_path_dsh/hw/soc/constraints/soc_top_pg2l200h.fdc  ports=89 loc=89 attrs=601
camera   Pango_version_project/sgm_4_path_dsh/constraints/camera_j26_pg2l200h.fdc      ports=28 loc=28 attrs=172
pango    pango/constraint/sgm_axil_62m5_pins.fdc                                        ports=92 loc=92 attrs=399
csv      Pango_version_project/sgm_4_path_dsh/constraints/camera_j26_pinmap.csv         rows=34 camera_rows=28
pin_conflicts=0 port_conflicts=0 identical_duplicates=0
camera: expected=28, ports_with_loc=28, missing_loc=0 missing_vccio=0 missing_standard=0 missing_direction=0
        vccio_values={'3.3': 28}, standard_values={'LVCMOS33': 28}, direction_values={'INOUT': 2, 'INPUT': 22, 'OUTPUT': 4}
        csv_missing_in_fdc=0 csv_extra_in_fdc=0 mismatches=0
top: checked=True ports=117 fdc_ports=117 missing_loc=0 missing_vccio=0 missing_standard=0 unknown_fdc_ports=0
RESULT: PASS (errors=0 warnings=0)   EXIT=0
```
负向自测（`%TEMP%` 的临时副本，不动仓库）：把 `cmr_1_din[7]` 的 LOC 从 AC23 改成 SOC 已用的 C2 → `pin_conflicts=1`、`ERROR pin C2 -> ports cmr_1_din[7], mem_dq[31]`、`RESULT: FAIL`、**EXIT=1**；同时改 CSV 一个 LOC → 报 mismatch 但仍是 warning。全空目录（缺全部输入）→ 6 warnings、0 errors、`RESULT: PASS`、EXIT=0（符合“只有明确 LOC 冲突才致命”）。

## 局限（必须知道）
- 只解析 `define_attribute {p:PORT} {ATTR} {VALUE}` 字面形式；不执行 Tcl 变量/循环/条件/续行拼接，不解析 `set_false_path`、`create_clock/generated_clock`、时序、`PAP_LOC` 单元位置等；不是完整 FDC 语法检查器。
- 不检查 pin 是否真的可用/属于正确 Bank/时钟专用脚、电气兼容（VCCIO vs IOSTANDARD vs 外部电平）、差分对、驱动强度、板级连通性（如相机模组 DOVDD 2.8 进 3.3 Bank 的电气项仍需硬件确认）；这些只能由 PDS 约束检查/原理图/上板确认。
- 顶层端口解析是粗略 ANSI 头 regex：不支持参数化端口、宏、非 ANSI 头、复杂类型；解析不完整只记 warning（`top.checked=false`/`parse_warnings`），不会让退出码变 1。
- CSV 只是既有记录（含 MES50HP 参考电平列与注释）；脚本只做相机信号 LOC/direction 一致性比对，不代表 CSV 是板级签核。
- 相机 FDC 实际在项目 `constraints/`（而非 `hw/soc/constraints/`）；脚本两个位置都查。
- 只读：不写任何文件、无缓存/临时产物。修改约束后按正常评审/版本流程走，不要把 validator 输出当修改授权。
