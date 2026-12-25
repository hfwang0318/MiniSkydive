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
set "ICON_ARG="
if exist "assets\MiniSkydive.ico" set "ICON_ARG=--icon=assets\MiniSkydive.ico"

if exist "windows\miniskydive_win.py" (
    set "ENTRY=windows\miniskydive_win.py"
) else (
    set "ENTRY=miniskydive_win.py"
)

"%PY%" -m PyInstaller --noconfirm --clean --noconsole --onefile --name MiniSkydive %ICON_ARG% "%ENTRY%"
echo [OK] Standalone executable ready at dist\MiniSkydive.exe
