@echo off
cd /d "%~dp0"
where py >nul 2>&1
if errorlevel 1 (
  python start_robot.py --open %*
) else (
  py -3 start_robot.py --open %*
)
if errorlevel 1 pause
