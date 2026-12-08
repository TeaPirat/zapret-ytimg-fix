@echo off
net session >nul 2>&1
if %errorlevel% neq 0 (
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -ArgumentList '%*' -Verb RunAs"
    exit /b
)
cd /d "%~dp0"
if /i "%~1"=="remove" (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0ytimg-fix.ps1" -Remove
) else if /i "%~1"=="check" (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0ytimg-fix.ps1" -Check
) else if /i "%~1"=="dryrun" (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0ytimg-fix.ps1" -DryRun
) else (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0ytimg-fix.ps1"
)
pause
