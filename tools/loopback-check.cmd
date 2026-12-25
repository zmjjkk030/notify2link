@echo off
rem Double-click wrapper: passes extra args through, bypasses the execution policy.
rem   loopback-check.cmd
rem   loopback-check.cmd -Port 9000 -WaitSeconds 180
setlocal
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0loopback-check.ps1" %*
echo.
echo exit code: %errorlevel%
pause
