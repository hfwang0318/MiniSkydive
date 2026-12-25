#!/bin/sh
# Run from Finder or from a terminal without depending on its working directory.
cd "$(dirname "$0")" || exit 1
for py in python3.12 python3.11 python3.13 python3.10 python3; do
    if command -v "$py" >/dev/null 2>&1 && "$py" -c 'import sys; sys.exit(not (10 <= sys.version_info.minor <= 13 and sys.version_info.major == 3))'; then
        exec "$py" start_robot.py --open "$@"
    fi
done
echo 'SkyDive-Arena requires Python 3.10–3.13. Please install Python 3.12.'
exit 1
