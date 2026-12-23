---
name: soc-project-handoff
description: 接手SGM PG2L200H整机SoC开发时先恢复事实、判断完成边界并选择下一步；防止沿用旧D32/PGL50H口径或把评估工程当整机交付。
---

# SoC Project Handoff

## 何时使用
新agent接手、上下文压缩后恢复、或多个agent并行开发前。

## 步骤
1. 读 `Pango_version_project/sgm_4_path_dsh/SOC_SPEC.md`（当前v2.0）和 `MIGRATION_PG2L200H.md` 的“最新状态”。实际文件/日志优先于会话叙述。
2. 确认当前目标验收口径：用户当前要求**整机工程可由PDS打开看时序和资源，功能验证暂时不做**；不是只交独立算法核。
3. 盘点已实现/未实现：目前只有独立HMIC BIST、独立D64 AXI-Lite评估、J26约束、UART基础RTL等；整机顶层、相机采集、校正、DMA互连、显示PLL/TMDS等须继续或核实是否已被其他agent新增。
4. 修改前先找最新文件/报告时间；避免覆盖其他agent工作。写模块放清晰子目录，保留原参考/评估工程。
5. 每完成一项，把命令、退出码、报告路径、真实通过/失败原因写入 `MIGRATION_PG2L200H.md`；结论只从当前日志/文件确认。

## 硬性禁止/易错
- 不要恢复D=32两路径、`sgm_2path_ref`；用户选择原版四路径D=64。
- 不要把旧HMIC v1.10 Simplified或旧720p/MS7210当最终规格。
- 不要把FZ/200Pro+的LOC复制到盘古MINI；电气可借鉴，LOC只能来自MINI官方映射。
- PDS2025.2 `gen_bit_stream`要求全部顶层I/O有位置；独立评估工程缺板级约束时bitstream失败如实报告，不伪称收尾。
- 仅当整机工程、真实时序/资源报告、未完成清单核实后才可标记目标完成。
