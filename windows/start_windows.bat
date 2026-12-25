@echo off
setlocal
cd /d "%~dp0\.."

if not exist ".venv\Scripts\python.exe" (
    echo [ERR] Virtual environment not found. Run windows\install_windows.bat first.
    exit /b 1
)

if not defined PORT_BRAIN set PORT_BRAIN=8790
echo [MiniSkydive] Starting MiniSkydive Brain on http://127.0.0.1:%PORT_BRAIN% ...
start "MiniSkydive-Brain" /min ".venv\Scripts\python.exe" -m skydive_agent.cli serve --config config.toml --target windows --live --port %PORT_BRAIN%

timeout /t 2 /nobreak >nul
echo [MiniSkydive] Launching MiniSkydive Windows Floating Companion...
".venv\Scripts\python.exe" windows\miniskydive_win.py --url ws://127.0.0.1:%PORT_BRAIN%/v1/session
