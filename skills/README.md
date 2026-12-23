# SGM SoC Agent Team — 项目技能包

本目录是给后续agent团队的**工作流技能**，不是功能规格本身。权威顺序：用户最新指令 > `Pango_version_project/sgm_4_path_dsh/SOC_SPEC.md` v2.0（功能/接口基线） > `MIGRATION_PG2L200H.md`（实测/完成状态） > 本技能包（操作经验）。

## 先加载

每个接手agent先读 `skills/soc-project-handoff/SKILL.md`，再按任务加载：

| 任务 | 技能 |
|---|---|
| 用PDS构建/检查时序资源/交付可打开工程 | [pds-pg2l200h-build](pds-pg2l200h-build/SKILL.md) |
| 生成/重生成Pango IP（DDR、PLL、RAM等） | [pango-ip-compiler-gui](pango-ip-compiler-gui/SKILL.md) |
| 接J26相机、判断Bank电压/电气/约束 | [pangu200kmini-camera-io](pangu200kmini-camera-io/SKILL.md) |
| 修改/接入SGM计算核、理解D64数值/接口 | [sgm-d64-baseline](sgm-d64-baseline/SKILL.md) |
| SoC总线、DMA、标准AXI互连与开源库 | [soc-axi-integration](soc-axi-integration/SKILL.md) |

## 当前硬约束速记

- 器件 `Logos2 / PG2L200H / -6 / FBB676`，盘古200K MINI。
- SGM **四路径D=64原版，`MAX_MATCH_DEPTH_WIDTH=6`**；不要恢复D32/两路径/新两路径黄金。
- DDR **HMIC_S v1.16a Standard AXI4**，不是旧v1.10 Simplified。
- HDMI最终**1080p60直接TMDS/OSERDES**，不是MS7210并行RGB或旧720p。
- 相机J26，全部Bank L7按3.3 V、LVCMOS33；活动约束 `Pango_version_project/sgm_4_path_dsh/constraints/camera_j26_pg2l200h.fdc`。
- 只生成/检查构建产物，不在未经用户明确要求时烧录；用户当前验收仅要求工程可由PDS手动打开查看时序/资源，功能验证可后置。
- 当前**没有完整整机SoC工程**。已存在的是独立IP/BIST、独立D64评估、UART等基础RTL；不要误报完成。

## 事实/产物入口

- [功能规格v2.0](../Pango_version_project/sgm_4_path_dsh/SOC_SPEC.md)
- [迁移记录](../Pango_version_project/sgm_4_path_dsh/MIGRATION_PG2L200H.md)
- [相机模组电气分析](../Pango_version_project/sgm_4_path_dsh/CAMERA_MODULE_INTERFACE.md)
- [GitHub调研](../Pango_version_project/sgm_4_path_dsh/GITHUB_SIMILAR_PROJECTS.md)
- [目标工程目录](../Pango_version_project/sgm_4_path_dsh)
