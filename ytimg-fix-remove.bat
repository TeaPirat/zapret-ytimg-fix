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
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -Remove
pause
