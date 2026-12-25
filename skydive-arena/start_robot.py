"""Launch the optional local MuJoCo server without modifying the system Python."""
from pathlib import Path
import hashlib
import os
import subprocess
import sys
import venv

ROOT = Path(__file__).resolve().parent


def main():
    if not (3, 10) <= sys.version_info[:2] <= (3, 13):
        raise SystemExit("Use Python 3.10–3.13, e.g. Python 3.12, to run E5.")
    req = ROOT / "robot" / "requirements.txt"
    version = hashlib.sha256(req.read_bytes()).hexdigest()[:10]
    folder = Path.home() / ".cache" / "SkyDive-Arena" / (sys.implementation.cache_tag + "-" + version)
    python = folder / ("Scripts/python.exe" if os.name == "nt" else "bin/python")
    ready = folder / ".installed"
    if not ready.exists() or not python.is_file():
        print("Setting up MuJoCo in", folder, flush=True)
        venv.EnvBuilder(with_pip=True).create(folder)
        subprocess.run([str(python), "-I", "-m", "pip", "install",
                        "--disable-pip-version-check", "-r", str(req)], check=True)
        subprocess.run([str(python), "-I", "-c", "import mujoco, numpy, aiohttp"], check=True)
        ready.touch()
    os.chdir(ROOT)
    os.environ.pop("PYTHONPATH", None)
    os.execv(str(python), [str(python), "-B", "robot/server.py", *sys.argv[1:]])


if __name__ == "__main__":
    main()
