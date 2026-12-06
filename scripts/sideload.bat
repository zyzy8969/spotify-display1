@echo off
rem Double-click: download the newest IPA from GitHub, load it into Sideloadly, press Start.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0sideload.ps1" %*
echo.
pause
