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
if /i "%~1"=="remove" (
    powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -Remove
) else if /i "%~1"=="check" (
    powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -Check
) else if /i "%~1"=="dryrun" (
    powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -DryRun
) else if /i "%~1"=="youtube" (
    powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -YouTubeOnly
) else if /i "%~1"=="discord" (
    powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -DiscordOnly
) else if /i "%~1"=="autostart" (
    powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -InstallTask
) else if /i "%~1"=="autostart-remove" (
    powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -RemoveTask
) else if /i "%~1"=="warp" (
    powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -FixWarp
) else if /i "%~1"=="warp-undo" (
    powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -UndoWarp
) else (
    powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1"
)
pause
