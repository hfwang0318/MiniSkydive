@echo off
setlocal
cd /d "%~dp0\.."

if not exist ".venv\Scripts\python.exe" (
    echo [ERR] Virtual environment not found. Run windows\install_windows.bat first.
    exit /b 1
)

set "PY=.venv\Scripts\python.exe"
if not defined PORT_BRAIN set PORT_BRAIN=8790
if not defined SKYDIVE_STARTUP_TIMEOUT set SKYDIVE_STARTUP_TIMEOUT=90

set "BRAIN_ARGS="
"%PY%" windows\brain_health.py --port %PORT_BRAIN%
if errorlevel 1 (
    echo [MiniSkydive] Starting MiniSkydive Brain on http://127.0.0.1:%PORT_BRAIN% ...
    echo [MiniSkydive] Waiting for the brain to become ready ^(up to %SKYDIVE_STARTUP_TIMEOUT%s^)...
    "%PY%" windows\brain_health.py --port %PORT_BRAIN% --wait %SKYDIVE_STARTUP_TIMEOUT% --spawn
    if errorlevel 4 goto :brain_failed
    if errorlevel 3 (
        echo [MiniSkydive] Reusing the MiniSkydive Brain already running on http://127.0.0.1:%PORT_BRAIN%
    ) else if errorlevel 1 (
        echo [ERROR] MiniSkydive brain failed to start on 127.0.0.1:%PORT_BRAIN%.
        goto :brain_failed
    ) else (
        set "BRAIN_ARGS=--owns-backend"
    )
) else (
    echo [MiniSkydive] Reusing the MiniSkydive Brain already running on http://127.0.0.1:%PORT_BRAIN%
)

echo [MiniSkydive] Launching MiniSkydive Windows Floating Companion...
"%PY%" windows\miniskydive_win.py --url ws://127.0.0.1:%PORT_BRAIN%/v1/session %BRAIN_ARGS%
exit /b %ERRORLEVEL%

:brain_failed
exit /b 1
