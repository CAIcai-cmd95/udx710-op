@echo off
chcp 65001 >nul
set PYTHONUTF8=1
set PYTHONIOENCODING=utf-8:replace
setlocal
title SY108 一键刷机（系统自带 短信转发 + DDNSTO）
cd /d "%~dp0"
rem ---- Python / paramiko check (auto install if missing) ----
python -c "import paramiko" >nul 2>&1
if errorlevel 1 python -m pip install -q --disable-pip-version-check paramiko
python -c "import paramiko" >nul 2>&1
if errorlevel 1 (
    echo [paramiko missing] run: python -m pip install paramiko
    pause
    exit /b 1
)

echo ==========================================================
echo   SY108 一键刷机
echo   uboot + recovery + 已集成插件的系统镜像
echo   刷完即可用：服务 -^> 短信转发 / DDNSTO 远程访问
echo ==========================================================
echo.

rem ---- 文件自检 ----
set MISS=
for %%F in (spd_dump.exe fdl1 fdl2 Channel9.dll uboot.bin recovery.bin flash_deploy.py) do (
    if not exist "%%F" (
        echo [缺少] %%F
        set MISS=1
    )
)
if not exist "sysupgrade-集成插件.bin" (
    echo [缺少] sysupgrade-集成插件.bin
    set MISS=1
)
if defined MISS (
    echo.
    echo 目录不完整，请从完整包里补齐后再运行。
    pause
    exit /b 1
)

python --version >nul 2>&1
if errorlevel 1 (
    echo [缺少 Python] 请先安装 Python 3 并勾选 Add to PATH。
    pause
    exit /b 1
)

echo 刷机前请按顺序做（顺序错了连不上 BootROM）：
echo   1) 拔数据线，设备彻底断电（无电池机型拔线即断电）
echo   2) 短接刷机触点并保持
echo   3) 数据线插机箱【后置】USB 口（不要前面板、不要扩展坞）
echo   4) 出现进度条后立刻松开短接，之后不要再碰触点
echo.
echo 已断电、已短接，按任意键开始……
pause >nul

echo.
echo [1/2] 写启动链： recovery + uboot
echo ----------------------------------------------------------
spd_dump.exe --wait 600 skip_confirm 1 exec_addr 0x3f28 fdl fdl1 0x28007000 fdl fdl2 0x9efffe00 exec timeout 180000 w recovery recovery.bin w uboot uboot.bin reset
if errorlevel 1 (
    echo.
    echo [警告] spd_dump 返回非 0。若只出现 1 个进度条或报 send_fail，
    echo        部署段会连不上 192.168.9.1；那就先用「一键恢复原厂」目录的脚本回滚 uboot。
    echo        这里先继续尝试连接 Recovery。
    echo.
)

echo.
echo [2/2] 等设备进入 Recovery，写入系统镜像（含插件）
echo ----------------------------------------------------------
python flash_deploy.py --image "sysupgrade-集成插件.bin"
set RC=%ERRORLEVEL%

echo.
if "%RC%"=="0" (
    echo ==========================================================
    echo   完成。浏览器打开 http://192.168.9.1
    echo   菜单：服务 -^> 短信转发 / DDNSTO 远程访问
    echo ==========================================================
) else (
    echo [失败] 部署段返回 %RC%，按上面日志定位。
    echo        设备通常还停在 Recovery 192.168.9.1，可直接只重跑第 2 步：
    echo        python flash_deploy.py --image "sysupgrade-集成插件.bin"
)
pause
