---
name: pds-gui-rebuild-audit
description: 用PDS 2025.2 GUI或脚本确认“改过的RTL是否真的进入位流”；处理Compile Outdated、只重生成位流的时间戳假更新、Rerun All后单独Generate Bitstream、SCBV警告及新鲜产物留证。
---

# PDS GUI 重建与位流新鲜度审计

## 何时使用
PDS GUI显示 `Compile Outdated` / `Device Map Outdated`，或用户问“修正代码后重新生成比特流了吗”，或需要交付可由PDS打开的工程/时序报告。

## 已验证事实（soc_top，2026-12-23）
- GUI直接打开CLI生成的工程时可能显示Outdated，不能据此断定旧位流过期；先比较RTL mtime、各task日志mtime和位流内容。
- **只执行 Process → Run Flow → Run Generate Bitstream 不会重编前置阶段**。它可从旧PnR DB重新封包。新sbit与旧的载荷相同，仅内嵌日期/时间头部若干字节改变，SHA也随之改变；不能用“SHA变了”证明逻辑已更新。
- **正确流程**：Process → Rerun All → 确认Warning→Yes；日志应依次出现 Compile、Synthesize、Device Map、Place、Route、Route Optimize、Report Timing。Rerun All结束后Generate Bitstream仍可能未执行，需要再执行 Process → Run Flow → Run Generate Bitstream。
- 验证新位流：比较各阶段 `prj_tasks/**/run.log` mtime；解析新`report_timing`；对比新旧sbit长度/差异位置。若差异只在头部日期时间，逻辑可能相同；真正重建后若逻辑变化，载荷应改变。
- 一个实测例子：旧v0.13 sbit→只Generate的新文件差异6字节（头部时间）；真正Rerun All+Generate后与旧v0.13仍只差5字节头部时间，说明旧v0.13已包含当时全部修正；最终报告仍Some Constraints Violated（OSERDES skew），不能声称全过。后续v0.15-CLK4另有新报告All Constraints Met，以最新文件为准。

## GUI操作要点
- 可先在shell用 `Start-Process pds.exe -ArgumentList '"abs\path\project.pds"'` 打开现有工程；CUA用`getApp/getWindows/getScreenshot/getAccessibilityTree`。
- PDS主窗菜单：点击Process后，`win.getAccessibilityTree({includeMenus:true,maxDepth:10})`能读到弹出菜单项；QMenu不在主窗截图中，别只靠坐标截图判断。
- `Rerun All`会出现Warning窗“This operation will rerun all the actions, are you sure?”；单独`getAccessibilityTree`可能因native模态阻塞超时，用warning自己的`getScreenshot()`并按Yes按钮坐标click。
- 也可在底部Tcl Console输入`help`、`help get_tasks`等；PDS console日志记录真实`launch_tasks`命令。读详细task状态以GUI为准。
- 等GUI长任务结束：本窗口工具调用可能NATIVE_TIMEOUT但构建继续；用文件系统mtime/run.log/进程检查，不要重复触发。

## 产物与残余警告
- 最终新位流通常在 `<project>/prj_tasks/pnr_1/generate_bitstream/soc_top.sbit`，新报告在`<project>/prj_tasks/pnr_1/report_timing/soc_top.rtr`。旧版本顶层`soc_top_v*.sbit`/report是基线，不自动覆盖。
- 生成时可能有 `C: Bitstream-2001: SCBV has not been set...`。这是非致命警告但烧录前必须按实际PCB在bitstream configuration查/设SCBV（未知不要乱填）；不要声称已完全签核。
- 将新sbit/报告复制到带时间戳的目录，记录SHA-256、长度、报告摘要、GUI截图、文件mtime。审计脚本/命令见`skills/AUTOMATION_OPPORTUNITIES.md`的P1候选。
