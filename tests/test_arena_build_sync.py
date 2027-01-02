"""Regression checks for SkyDive-Arena generated artifacts that are committed to the repo."""
from __future__ import annotations

import re
from pathlib import Path

ARENA_DIR = Path(__file__).resolve().parent.parent / "skydive-arena"


def test_cups_html_shared_prep_block_matches_prep_css():
    """`skydive-arena/build.py` syncs prep.css into cups.html; the committed copy must stay in sync."""
    html = (ARENA_DIR / "cups.html").read_text(encoding="utf-8")
    match = re.search(r'<style id="shared-prep">(.*?)</style>', html, re.S)
    assert match is not None, "cups.html is missing the shared-prep style block"
    prep = (ARENA_DIR / "prep.css").read_text(encoding="utf-8").strip()
    assert prep, "prep.css is empty"
    assert prep in match.group(1), (
        "skydive-arena/cups.html is stale relative to prep.css; run `python skydive-arena/build.py` and commit cups.html"
    )
