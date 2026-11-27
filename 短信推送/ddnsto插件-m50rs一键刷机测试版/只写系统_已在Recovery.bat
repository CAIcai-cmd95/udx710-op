@echo off
chcp 65001 >nul
set PYTHONUTF8=1
set PYTHONIOENCODING=utf-8:replace
setlocal
title SY108 只写系统（设备已在 Recovery）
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
echo   设备已经停在 Recovery 192.168.9.1时用这个
echo   只写系统镜像，不动 uboot / recovery
echo ==========================================================
echo.
if not exist "sysupgrade-集成插件.bin" (
    echo [缺少] sysupgrade-集成插件.bin
    pause & exit /b 1
)
echo 按任意键开始写入……
pause >nul
python flash_deploy.py --image "sysupgrade-集成插件.bin"
echo.
if "%ERRORLEVEL%"=="0" (
    echo 完成：http://192.168.9.1  菜单：服务 -^> 短信转发 ／ DDNSTO 远程访问
)
pause
