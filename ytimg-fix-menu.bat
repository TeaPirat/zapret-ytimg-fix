@echo off
setlocal EnableExtensions EnableDelayedExpansion
powershell -NoProfile -Command "exit ([int](-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)))"
if not errorlevel 1 goto :elevated
if "%_YTF_ELEVATED%"=="1" goto :elevate_fail
set "_YTF_ELEVATED=1"
set "_YTF_SELF=%~f0"
set "_YTF_ARGS=%*"
powershell -NoProfile -Command "$ErrorActionPreference='Stop'; if ([string]::IsNullOrWhiteSpace($env:_YTF_ARGS)) { Start-Process -FilePath $env:_YTF_SELF -Verb RunAs } else { Start-Process -FilePath $env:_YTF_SELF -ArgumentList $env:_YTF_ARGS -Verb RunAs }"
if errorlevel 1 goto :elevate_fail
exit /b 0

:elevate_fail
echo.
echo Administrator privileges are required. Right-click this file and select "Run as administrator".
pause
exit /b 1

:elevated
cd /d "%~dp0"

:menu
cls
echo ==================================================
echo   zapret-ytimg-fix v2.5 - Menu
echo ==================================================
echo   Tip: Turn OFF VPN first and make sure zapret is running.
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
if not defined choice goto :menu
set "choice=!choice:"=!"
set "choice=!choice: =!"

if "!choice!"=="1" goto :opt1
if "!choice!"=="2" goto :opt2
if "!choice!"=="3" goto :opt3
if "!choice!"=="4" goto :opt4
if "!choice!"=="5" goto :opt5
if "!choice!"=="6" goto :opt6
if "!choice!"=="7" goto :opt7
if "!choice!"=="8" goto :opt8
if "!choice!"=="9" goto :opt9
if "!choice!"=="10" goto :opt10
if "!choice!"=="0" exit /b 0
goto :menu

:opt1
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1"
pause
goto :menu

:opt2
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -YouTubeOnly
pause
goto :menu

:opt3
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -DiscordOnly
pause
goto :menu

:opt4
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -FixWarp
pause
goto :menu

:opt5
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -UndoWarp
pause
goto :menu

:opt6
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -Check
pause
goto :menu

:opt7
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -DryRun
pause
goto :menu

:opt8
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -InstallTask
pause
goto :menu

:opt9
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -RemoveTask
pause
goto :menu

:opt10
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -Remove
pause
goto :menu
