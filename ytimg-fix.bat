@echo off
setlocal EnableExtensions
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
set "_YTF_CMD=%~1"
if defined _YTF_CMD set "_YTF_CMD=%_YTF_CMD:"=%"
if /i "%_YTF_CMD%"=="remove" goto :run_remove
if /i "%_YTF_CMD%"=="check" goto :run_check
if /i "%_YTF_CMD%"=="dryrun" goto :run_dryrun
if /i "%_YTF_CMD%"=="youtube" goto :run_youtube
if /i "%_YTF_CMD%"=="discord" goto :run_discord
if /i "%_YTF_CMD%"=="autostart" goto :run_autostart
if /i "%_YTF_CMD%"=="autostart-remove" goto :run_autostart_remove
if /i "%_YTF_CMD%"=="warp" goto :run_warp
if /i "%_YTF_CMD%"=="warp-undo" goto :run_warp_undo
if /i "%_YTF_CMD%"=="strategy" goto :run_strategy
if /i "%_YTF_CMD%"=="site" goto :run_site
if /i "%_YTF_CMD%"=="ipv4" goto :run_ipv4
if /i "%_YTF_CMD%"=="ipv4-remove" goto :run_ipv4_remove
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1"
goto :done

:run_remove
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -Remove
goto :done

:run_check
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -Check
goto :done

:run_dryrun
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -DryRun
goto :done

:run_youtube
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -YouTubeOnly
goto :done

:run_discord
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -DiscordOnly
goto :done

:run_autostart
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -InstallTask
goto :done

:run_autostart_remove
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -RemoveTask
goto :done

:run_warp
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -FixWarp
goto :done

:run_warp_undo
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -UndoWarp
goto :done

:run_strategy
if /i "%~2"=="all" goto :run_strategy_all
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -TestStrategies
goto :done

:run_strategy_all
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -TestStrategies -All
goto :done

:run_site
if "%~2"=="" goto :site_usage
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -Site "%~2"
goto :done

:site_usage
echo.
echo Usage: ytimg-fix.bat site ^<domain or URL^>
echo Example: ytimg-fix.bat site i.ytimg.com
goto :done

:run_ipv4
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -IPv4Only
goto :done

:run_ipv4_remove
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -IPv4OnlyRemove
goto :done

:done
pause
