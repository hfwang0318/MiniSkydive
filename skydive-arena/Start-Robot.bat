@echo off
setlocal enabledelayedexpansion
cd /d "%~dp0"

rem Pick an installed Python 3.10-3.13 like Start-Robot.command does; "py -3" may be 3.14+.
set "PY="
for %%V in (3.12 3.11 3.13 3.10) do (
  if not defined PY (
    call py -%%V -c "import sys; sys.exit(0 if (sys.version_info.major == 3 and 10 <= sys.version_info.minor <= 13) else 1)" >nul 2>&1
    if !errorlevel! equ 0 set "PY=py -%%V"
  )
)
if not defined PY (
  call python -c "import sys; sys.exit(0 if (sys.version_info.major == 3 and 10 <= sys.version_info.minor <= 13) else 1)" >nul 2>&1
  if !errorlevel! equ 0 set "PY=python"
)
if not defined PY (
  call py -3 -c "import sys; sys.exit(0 if (sys.version_info.major == 3 and 10 <= sys.version_info.minor <= 13) else 1)" >nul 2>&1
  if !errorlevel! equ 0 set "PY=py -3"
)
if not defined PY (
  echo SkyDive-Arena requires Python 3.10-3.13. Please install Python 3.12.
  pause
  exit /b 1
)

%PY% start_robot.py --open %*
if errorlevel 1 pause
