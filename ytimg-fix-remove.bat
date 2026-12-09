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
powershell -NoProfile -ExecutionPolicy Bypass -File ".\ytimg-fix.ps1" -Remove
pause
