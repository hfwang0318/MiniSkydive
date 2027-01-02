"""Regression checks for the Windows and Linux build / install scripts."""
from __future__ import annotations

import os
import shutil
import subprocess
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parent.parent


def _text(rel: str) -> str:
    return (REPO_ROOT / rel).read_text(encoding="utf-8")


def test_gitignore_covers_windows_and_arena_build_outputs():
    entries = {ln.strip() for ln in _text(".gitignore").splitlines()}
    for expected in ("windows/build/", "windows/*.spec", "/SkyDive-Arena.html", "dist/"):
        assert expected in entries, f".gitignore must ignore build artifact {expected!r}"


def test_build_exe_bat_aborts_on_failure_and_resolves_icon_in_both_layouts():
    bat = _text("windows/build_exe.bat")
    # Source checkout layout (windows/) and packaged zip layout (root/) both ship the icon at assets/.
    assert "--icon=assets\\MiniSkydive.ico" in bat
    assert "--icon=..\\assets\\MiniSkydive.ico" in bat
    # A failed pip install / PyInstaller run must exit non-zero instead of printing [OK].
    assert bat.count("if errorlevel 1") >= 2
    assert 'if not exist "dist\\MiniSkydive.exe"' in bat
    ok_index = bat.index("[OK] Standalone executable ready")
    assert "exit /b 1" in bat[:ok_index]


def test_install_windows_bat_checks_python_version_and_venv_creation():
    bat = _text("windows/install_windows.bat")
    assert "sys.version_info >= (3, 11)" in bat
    assert 'if not exist ".venv\\Scripts\\python.exe"' in bat


def test_package_windows_sh_preflights_toolchain():
    sh = _text("windows/package_windows.sh")
    preflight = sh[: sh.index("STAGE=")]
    assert "for tool in rsync zip unzip curl go" in preflight
    assert 'command -v "$tool"' in preflight
    assert ".venv/bin/python" in preflight


def test_package_windows_includes_brain_health():
    sh = _text("windows/package_windows.sh")
    assert 'cp "$ROOT/windows/brain_health.py" "$PKG/windows/brain_health.py"' in sh
    assert 'test -f "$VERIFY_DIR/windows/brain_health.py"' in sh


def test_start_windows_bat_waits_for_brain_and_reuses_running_instance():
    bat = _text("windows/start_windows.bat")
    # No fixed sleep: poll /health like the Go launcher and linux/start_linux.sh.
    assert "timeout /t 2" not in bat
    assert "windows\\brain_health.py --port %PORT_BRAIN%" in bat
    assert "--wait %SKYDIVE_STARTUP_TIMEOUT% --spawn" in bat
    assert "Get-Content" not in bat
    # A brain that never becomes ready must abort with the log tail, not launch
    # the companion against a dead websocket.
    assert "brain failed to start" in bat
    assert "exit /b 1" in bat
    # An already-running brain is reused; only a self-started one is owned.
    assert "Reusing the MiniSkydive Brain already running" in bat
    assert "--owns-backend" in bat
    spawn = bat.split("--spawn", 1)[1]
    assert spawn.index("if errorlevel 3") < spawn.index("if errorlevel 1") < spawn.index("--owns-backend")
    assert "Reusing" in spawn.split("if errorlevel 1", 1)[0]


def test_install_linux_sh_checks_ensurepip_before_venv_branch():
    sh = _text("linux/install_linux.sh")
    # Without python3-venv (Debian/Ubuntu), venv --help succeeds but the actual
    # venv creation fails; the script must fall through to the uv path instead.
    assert '"$PYTHON_BIN" -c \'import ensurepip\'' in sh
    ensurepip_probe = sh.index("import ensurepip")
    uv_fallback = sh.index('uv venv --clear --seed --python "${SYS_PY:-3.12}"')
    assert ensurepip_probe < uv_fallback
    assert 'rm -rf -- "$ROOT/.venv"' in sh[ensurepip_probe:uv_fallback]
    assert "${UV_INSTALL_DIR:-}" in sh and "${XDG_BIN_HOME:-}" in sh
    assert """&& "$PY" -c 'import ensurepip' >/dev/null 2>&1""" in _text("linux/package_linux.sh")


def test_install_plugin_ps1_writes_bomless_utf8_json():
    ps1 = _text("plugin/install_plugin.ps1")
    assert "UTF8Encoding($false)" in ps1
    assert 'Set-Content -Path (Join-Path $Dst "mcp_config.json")' not in ps1


@pytest.mark.skipif(os.name != "posix" or not shutil.which("bash"), reason="requires POSIX shell utilities")
@pytest.mark.parametrize("packaged,has_uv", [(False, True), (True, False), (True, True)])
def test_linux_install_preserves_existing_venv_on_failure(tmp_path, packaged, has_uv):
    # Use an isolated PATH containing only shell utilities and local test doubles.
    tools = tmp_path / "tools"
    tools.mkdir()
    for name in ("dirname", "mkdir", "rm", "find", "head"):
        (tools / name).symlink_to(shutil.which(name))

    def executable(path, script):
        path.write_text("#!/bin/sh\n" + script, encoding="utf-8")
        path.chmod(0o755)

    venv = tmp_path / ".venv"
    (venv / "bin").mkdir(parents=True)
    executable(venv / "bin/python", "exit 0")
    sentinel = venv / "user-data"
    sentinel.write_text("keep", encoding="utf-8")
    executable(tools / "python3.12", """
if [ "$1" = -m ] && [ "$3" != --help ]; then
    echo failed > attempted
    exit 1
fi
exit 0
""")
    if has_uv:
        executable(tools / "uv", 'echo "$*" > uv-args\nexit 17')
    if packaged:
        script = tmp_path / "runtime/bootstrap.sh"
        source = _text("linux/package_linux.sh").split("<<'SH'\n", 1)[1].split("\nSH\n", 1)[0]
    else:
        script = tmp_path / "linux/install_linux.sh"
        source = _text("linux/install_linux.sh")
    script.parent.mkdir()
    script.write_text(source, encoding="utf-8")
    result = subprocess.run([shutil.which("bash"), str(script)], cwd=tmp_path,
                            env={"HOME": str(tmp_path), "PATH": str(tools)}, capture_output=True, timeout=10)
    assert result.returncode != 0
    if not packaged or not has_uv:
        assert (tmp_path / "attempted").exists(), result.stderr
    if has_uv:
        args = (tmp_path / "uv-args").read_text().split()
        assert "venv" in args and "--clear" not in args
    assert sentinel.read_text() == "keep"
