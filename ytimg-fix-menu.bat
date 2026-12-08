@echo off
net session >nul 2>&1
if %errorlevel% neq 0 (
    set "_YTF_SELF=%~f0"
    set "_YTF_ARGS=%*"
    powershell -NoProfile -Command "$ErrorActionPreference='Stop'; if ([string]::IsNullOrWhiteSpace($env:_YTF_ARGS)) { Start-Process -FilePath $env:_YTF_SELF -Verb RunAs } else { Start-Process -FilePath $env:_YTF_SELF -ArgumentList $env:_YTF_ARGS -Verb RunAs }"
    if errorlevel 1 (
        echo.
        echo Administrator privileges are required. Right-click this file and select "Run as administrator".
        pause
        exit /b 1
    )
    exit /b 0
)
cd /d "%~dp0"

:menu
cls
echo ==================================================
echo   zapret-ytimg-fix v2.3 - Menu
echo ==================================================
echo.
echo   1. Fix YouTube + Discord (recommended)
echo   2. Fix YouTube only
echo   3. Fix Discord only
echo   4. Fix Cloudflare WARP (CF_HAPPY_EYEBALLS_MITM_FAILURE)
echo   5. Undo Cloudflare WARP fix
echo   6. Check status and diagnostics
echo   7. Dry-run preview (no changes)
echo   8. Enable auto-heal at Windows logon
echo   9. Disable auto-heal
echo  10. Remove YouTube/Discord fix (restore hosts)
echo   0. Exit
echo.
set "choice="
set /p choice=Select option [0-10]: 

if "%choice%"=="1" (
    powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1"
    pause
    goto menu
)
if "%choice%"=="2" (
    powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -YouTubeOnly
    pause
    goto menu
)
if "%choice%"=="3" (
    powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -DiscordOnly
    pause
    goto menu
)
if "%choice%"=="4" (
    powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -FixWarp
    pause
    goto menu
)
if "%choice%"=="5" (
    powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -UndoWarp
    pause
    goto menu
)
if "%choice%"=="6" (
    powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -Check
    pause
    goto menu
)
if "%choice%"=="7" (
    powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -DryRun
    pause
    goto menu
)
if "%choice%"=="8" (
    powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -InstallTask
    pause
    goto menu
)
if "%choice%"=="9" (
    powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -RemoveTask
    pause
    goto menu
)
if "%choice%"=="10" (
    powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -Remove
    pause
    goto menu
)
if "%choice%"=="0" exit /b 0
goto menu
