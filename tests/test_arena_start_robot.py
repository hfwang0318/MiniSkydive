"""Start-Robot.bat must pick a Python 3.10-3.13 interpreter like Start-Robot.command."""
from __future__ import annotations

from pathlib import Path

BAT = Path(__file__).resolve().parent.parent / "skydive-arena" / "Start-Robot.bat"


def test_start_robot_bat_probes_supported_python_versions():
    bat = BAT.read_text(encoding="utf-8")
    for minor in ("3.12", "3.11", "3.13", "3.10"):
        assert minor in bat
    assert "py -%%V" in bat
    assert "sys.version_info" in bat
    # The Python install manager returns negative exit codes for missing runtimes;
    # `if errorlevel 1` treats those as success, so the probe compares errorlevel to 0.
    assert "!errorlevel! equ 0" in bat
    assert "if not errorlevel 1" not in bat
