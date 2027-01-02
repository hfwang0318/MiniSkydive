@echo off
setlocal
cd /d "%~dp0\.."

echo [MiniSkydive] MiniSkydive Windows 10/11 Installer
where python >nul 2>nul
if errorlevel 1 (
    echo [ERROR] Python 3.11+ not found in PATH. Install Python 3.11 or 3.12 from python.org ^(check "Add Python to PATH"^).
    exit /b 1
)
python -c "import sys; raise SystemExit(0 if sys.version_info >= (3, 11) else 1)" >nul 2>nul
if errorlevel 1 (
    echo [ERROR] Python 3.11+ is required, but "python" is older or is the Microsoft Store stub.
    echo         Install Python 3.11 or 3.12 from python.org ^(check "Add Python to PATH"^) and run this script again.
    exit /b 1
)

if not exist ".venv\Scripts\python.exe" (
    echo [..] Creating virtual environment .venv...
    python -m venv .venv
    if not exist ".venv\Scripts\python.exe" (
        echo [ERROR] Failed to create .venv. Delete any broken .venv folder and run this script again.
        exit /b 1
    )
)

echo [..] Installing MiniSkydive brain + local SenseVoice ASR + Windows companion dependencies...
".venv\Scripts\python.exe" -m pip install --upgrade pip
".venv\Scripts\python.exe" -m pip install -e . mss
if errorlevel 1 (
    echo [ERROR] pip install failed. Check your network / Python version and run this script again.
    exit /b 1
)

echo [..] Installing Silero VAD ONNX weights ^(--no-deps: without the 2 GB PyTorch^)...
".venv\Scripts\python.exe" -m pip install --no-deps silero-vad
if errorlevel 1 (
    echo [WARN] silero-vad could not be installed; MiniSkydive will fall back to the built-in energy VAD.
    echo        Retry later with: .venv\Scripts\python.exe -m pip install --no-deps silero-vad
)

echo [..] Verifying local VAD...
".venv\Scripts\python.exe" -c "from skydive_agent.audio.vad import make_vad; from skydive_agent.config import load_config; print('[OK] Local VAD backend ready:', make_vad(load_config('config.toml').vad).backend_name)"
if errorlevel 1 (
    echo [ERROR] MiniSkydive could not be imported from .venv. Run this script again.
    exit /b 1
)

echo [OK] Installation complete! Run windows\start_windows.bat to launch MiniSkydive.
