@echo off
REM =============================================================================
REM run_sim.bat - 自动化仿真启动脚本
REM 功能: 调用 Modelsim, 依次执行编译和仿真 do 文件
REM =============================================================================

set SIM_DIR=%~dp0

echo ============================================
echo   SGM_4_PATH 自动化验证脚本
echo ============================================
echo.
echo [1/2] 启动 Modelsim 编译 + 加载...
echo.

REM 切换到脚本所在目录: compile.do / wave.do 中的 ../RTL 等路径按当前目录解析
pushd "%SIM_DIR%"
REM 启动 vsim, 先执行 compile.do (编译+加载设计), 再执行 wave.do (添加波形+运行)
vsim -do compile.do -do wave.do
popd

if %ERRORLEVEL% NEQ 0 (
    echo.
    echo ============================================
    echo   Simulation FAILED with error!
    echo ============================================
    pause
    exit /b %ERRORLEVEL%
)

echo.
echo ============================================
echo   Simulation completed!
echo ============================================
pause
