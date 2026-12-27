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
echo   zapret-ytimg-fix v2.6 - Menu
echo ==================================================
echo   Tip: Turn OFF VPN first and make sure zapret is running.
echo.
echo   :: FIX
echo   1. Fix YouTube + Discord (recommended)
echo   2. Fix YouTube only
echo   3. Fix Discord only
echo.
echo   :: TOOLS
echo   4. Strategy tester (fixes "i.ytimg.com cut by ISP on every IP")
echo   5. Site Doctor - diagnose any blocked site
echo   6. Check status and diagnostics
echo   7. Dry-run preview (no changes)
echo.
echo   :: CLOUDFLARE WARP
echo   8. Fix Cloudflare WARP (CF_HAPPY_EYEBALLS_MITM_FAILURE)
echo   9. Undo Cloudflare WARP fix
echo.
echo   :: EXTRAS
echo  10. Enable auto-heal at Windows logon
echo  11. Disable auto-heal
echo  12. IPv4-only mode ON  (fixes Discord voice / stalled images when IPv6 is broken)
echo  13. IPv4-only mode OFF
echo  14. Remove YouTube/Discord fix (full rollback)
echo   0. Exit
echo.
set "choice="
set /p choice=Select option [0-14]:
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
if "!choice!"=="11" goto :opt11
if "!choice!"=="12" goto :opt12
if "!choice!"=="13" goto :opt13
if "!choice!"=="14" goto :opt14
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
echo.
echo Tests every zapret strategy and switches to one that passes i.ytimg.com.
echo zapret is stopped several times during the test (3-10 min). Do not close the window.
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -TestStrategies
pause
goto :menu

:opt5
echo.
set "siteinput="
set /p "siteinput=Enter a domain or URL (example: example.com) and press Enter: "
if not defined siteinput goto :menu
set "siteinput=!siteinput:"=!"
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -Site "!siteinput!"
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
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -FixWarp
pause
goto :menu

:opt9
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -UndoWarp
pause
goto :menu

:opt10
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -InstallTask
pause
goto :menu

:opt11
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -RemoveTask
pause
goto :menu

:opt12
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -IPv4Only
pause
goto :menu

:opt13
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -IPv4OnlyRemove
pause
goto :menu

:opt14
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -Remove
pause
goto :menu
