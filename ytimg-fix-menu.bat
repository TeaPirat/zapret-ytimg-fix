@echo off
net session >nul 2>&1
if %errorlevel% neq 0 (
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -ArgumentList '%*' -Verb RunAs"
    exit /b
)
cd /d "%~dp0"

:menu
cls
echo ==================================================
echo   zapret-ytimg-fix v2.0 - Menu
echo ==================================================
echo.
echo   1. Fix YouTube + Discord (recommended)
echo   2. Fix YouTube only
echo   3. Fix Discord only
echo   4. Check status and diagnostics
echo   5. Dry-run preview (no changes)
echo   6. Enable auto-heal at Windows logon
echo   7. Disable auto-heal
echo   8. Remove fix completely (restore hosts)
echo   0. Exit
echo.
set "choice="
set /p choice=Select option [0-8]: 

if "%choice%"=="1" (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0ytimg-fix.ps1"
    pause
    goto menu
)
if "%choice%"=="2" (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0ytimg-fix.ps1" -YouTubeOnly
    pause
    goto menu
)
if "%choice%"=="3" (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0ytimg-fix.ps1" -DiscordOnly
    pause
    goto menu
)
if "%choice%"=="4" (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0ytimg-fix.ps1" -Check
    pause
    goto menu
)
if "%choice%"=="5" (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0ytimg-fix.ps1" -DryRun
    pause
    goto menu
)
if "%choice%"=="6" (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0ytimg-fix.ps1" -InstallTask
    pause
    goto menu
)
if "%choice%"=="7" (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0ytimg-fix.ps1" -RemoveTask
    pause
    goto menu
)
if "%choice%"=="8" (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0ytimg-fix.ps1" -Remove
    pause
    goto menu
)
if "%choice%"=="0" exit /b 0
goto menu
