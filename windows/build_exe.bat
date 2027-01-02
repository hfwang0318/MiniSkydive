@echo off
setlocal
cd /d "%~dp0"

echo [MiniSkydive] Building standalone MiniSkydive.exe with PyInstaller...
if exist ".venv\Scripts\python.exe" (
    set "PY=.venv\Scripts\python.exe"
) else if exist "..\.venv\Scripts\python.exe" (
    set "PY=..\.venv\Scripts\python.exe"
) else (
    set "PY=python"
)

"%PY%" -m pip install pyinstaller mss
if errorlevel 1 (
    echo [ERROR] Failed to install PyInstaller / mss. Check your network or Python installation.
    exit /b 1
)

set "ICON_ARG="
if exist "assets\MiniSkydive.ico" set "ICON_ARG=--icon=assets\MiniSkydive.ico"
if not defined ICON_ARG if exist "..\assets\MiniSkydive.ico" set "ICON_ARG=--icon=..\assets\MiniSkydive.ico"

if exist "windows\miniskydive_win.py" (
    set "ENTRY=windows\miniskydive_win.py"
) else (
    set "ENTRY=miniskydive_win.py"
)

"%PY%" -m PyInstaller --noconfirm --clean --noconsole --onefile --name MiniSkydive %ICON_ARG% "%ENTRY%"
if errorlevel 1 (
    echo [ERROR] PyInstaller build failed. See the log above for details.
    exit /b 1
)

if not exist "dist\MiniSkydive.exe" (
    echo [ERROR] PyInstaller finished but dist\MiniSkydive.exe was not produced.
    exit /b 1
)
echo [OK] Standalone executable ready at "%CD%\dist\MiniSkydive.exe"
