"""Regression tests for bounded on-disk frame retention in 7x24 sessions (issue #71 item 3)."""
from __future__ import annotations

import os
from pathlib import Path

from skydive_agent.audio.asr import MockASR
from skydive_agent.config import AppConfig, ContextConfig, load_config
from skydive_agent.context.history_store import (
    FrameRetentionPolicy,
    HistoryStore,
    frame_retention_from_config,
)
from skydive_agent.types import ScreenFrame


def _frame(seq: int, payload: bytes | None = None) -> ScreenFrame:
    body = payload if payload is not None else f"jpeg-{seq:04d}".encode()
    return ScreenFrame(jpeg_bytes=body, width=64, height=48, seq=seq, ts=1_700_000_000.0 + seq, mime_type="image/jpeg")


def _frame_names(store: HistoryStore) -> list[str]:
    return sorted(p.name for p in store.frames_dir.iterdir() if p.name.startswith("seq_") and p.is_file())


def _has_seq(names: list[str], seq: int) -> bool:
    return any(f"seq_{seq:04d}_" in name for name in names)


def test_frame_retention_prunes_oldest_by_count_with_hysteresis(tmp_path: Path) -> None:
    policy = FrameRetentionPolicy(max_files=10, max_bytes=0, min_keep=3)
    store = HistoryStore(tmp_path, session_id="count-cap", frame_retention=policy)

    for seq in range(1, 11):
        store.save_frame(_frame(seq))
    assert len(_frame_names(store)) == 10  # at the limit, nothing deleted yet

    store.save_frame(_frame(11))  # 11 > 10 -> trim down to low-water mark (85% of 10 = 8)
    names = _frame_names(store)
    assert len(names) == 8
    assert all(_has_seq(names, seq) for seq in range(4, 12))
    assert not any(_has_seq(names, seq) for seq in range(1, 4))
    assert store._frame_file_count == 8

    # History lines are append-only: every screenshot is still referenced in history.txt.
    history_text = store.history_path.read_text(encoding="utf-8")
    for seq in range(1, 12):
        assert f"seq={seq} " in history_text

    # Further captures stay bounded by max_files, and the newest frame is never pruned.
    for seq in range(12, 31):
        store.save_frame(_frame(seq))
    names = _frame_names(store)
    assert len(names) <= 10
    assert _has_seq(names, 30)
    assert store._frame_file_count == len(names)
    history_text = store.history_path.read_text(encoding="utf-8")
    for seq in range(1, 31):
        assert f"seq={seq} " in history_text


def test_frame_retention_prunes_by_bytes_and_always_keeps_newest_min_keep(tmp_path: Path) -> None:
    payload = b"x" * 300
    policy = FrameRetentionPolicy(max_files=0, max_bytes=1000, min_keep=2)
    store = HistoryStore(tmp_path, session_id="byte-cap", frame_retention=policy)

    for seq in range(1, 6):  # seq 4 crosses 1000 bytes -> trims down to 85% of 1000 = 850
        store.save_frame(_frame(seq, payload))

    names = _frame_names(store)
    assert len(names) == 3  # seq 1-2 pruned on the 4th save; seq 5 fits again
    assert all(_has_seq(names, seq) for seq in (3, 4, 5))
    assert store._frame_total_bytes == 900

    store.save_frame(_frame(6, payload))  # 1200 > 1000 -> trim down to 2 files (floor = min_keep = 2)
    names = _frame_names(store)
    assert len(names) == 2
    assert _has_seq(names, 5) and _has_seq(names, 6)
    assert store._frame_total_bytes == 600

    # Inconsistent policy (limit below min_keep) must still protect the newest min_keep frames.
    strict = HistoryStore(
        tmp_path,
        session_id="min-keep-floor",
        frame_retention=FrameRetentionPolicy(max_files=1, max_bytes=0, min_keep=4),
    )
    for seq in range(1, 8):
        strict.save_frame(_frame(seq))
    names = _frame_names(strict)
    assert len(names) == 4
    assert all(_has_seq(names, seq) for seq in (4, 5, 6, 7))


def test_frame_retention_prunes_by_age_and_ignores_other_files(tmp_path: Path) -> None:
    policy = FrameRetentionPolicy(max_files=0, max_bytes=0, max_age_s=60.0, min_keep=2)
    store = HistoryStore(tmp_path, session_id="age-cap", frame_retention=policy)
    for seq in range(1, 6):
        store.save_frame(_frame(seq))
    for seq in range(1, 6):
        matches = [p for p in store.frames_dir.iterdir() if p.name.startswith(f"seq_{seq:04d}_")]
        assert len(matches) == 1
        os.utime(matches[0], (1000.0 + seq, 1000.0 + seq))

    unrelated = store.frames_dir / "notes.txt"
    unrelated.write_text("keep me", encoding="utf-8")
    nested = store.frames_dir / "seq_nested.jpg"
    nested.mkdir()  # a directory with a frame-like name must never be treated as a frame file

    # Age out everything except the newest `min_keep` frames.
    res = store.prune_frames(now=11000.0)
    names = _frame_names(store)
    assert res.deleted_files == 3
    assert len(names) == 2
    assert _has_seq(names, 4) and _has_seq(names, 5)
    assert unrelated.read_text(encoding="utf-8") == "keep me"
    assert nested.is_dir()

    # Within the age window nothing is deleted.
    res2 = store.prune_frames(now=1036.0)
    assert res2.deleted_files == 0
    assert len(_frame_names(store)) == 2


def test_prune_on_startup_bounds_existing_session(tmp_path: Path) -> None:
    writer = HistoryStore(tmp_path, session_id="resume-cap", frame_retention=FrameRetentionPolicy(max_files=0, max_bytes=0))
    for seq in range(1, 21):
        writer.save_frame(_frame(seq))
    assert len(_frame_names(writer)) == 20

    resumed = HistoryStore(
        tmp_path,
        session_id="resume-cap",
        frame_retention=FrameRetentionPolicy(max_files=5, max_bytes=0, min_keep=2),
    )
    names = _frame_names(resumed)
    assert len(names) == 4  # 85% of 5 -> 4
    assert all(_has_seq(names, seq) for seq in (17, 18, 19, 20))
    # A resumed session keeps counting frame seq from history.txt, not from the files left on disk.
    assert resumed.last_frame_seq == 20


def test_recall_window_degrades_gracefully_after_frames_are_pruned(tmp_path: Path) -> None:
    policy = FrameRetentionPolicy(max_files=3, max_bytes=0, min_keep=1)
    store = HistoryStore(tmp_path, session_id="recall-after-prune", frame_retention=policy)
    for seq in range(1, 7):
        store.save_frame(_frame(seq), label="watch")
        store.log_user_input(f"goal {seq}", source="text", ts=1_700_000_000.0 + seq)
    store.log_user_input("final goal", source="text", ts=1_700_000_000.0 + 7)

    names = _frame_names(store)
    assert len(names) == 2  # pruned down to low-water mark of 3

    recalled = store.recall_window(max_images=8, max_lines=100)
    assert "final goal" in "\n".join(recalled.lines)
    assert recalled.total_matched_frames == len(names)
    assert len(recalled.frames) == len(names)
    assert all(Path(f.saved_path or "").is_file() for f in recalled.frames)


def test_frame_retention_config_wiring_and_toml_override(tmp_path: Path) -> None:
    defaults = ContextConfig()
    policy = frame_retention_from_config(defaults)
    assert policy.max_files == 4000
    assert policy.max_bytes == 1 << 30
    assert policy.max_age_s == 0.0
    assert policy.min_keep == 64

    cfg_path = tmp_path / "config.toml"
    cfg_path.write_text(
        "[context]\n"
        "frame_retention_max_files = 12\n"
        "frame_retention_max_bytes = 4096\n"
        "frame_retention_max_age_hours = 24\n"
        "frame_retention_min_keep = 3\n",
        encoding="utf-8",
    )
    cfg = load_config(cfg_path)
    policy = frame_retention_from_config(cfg.context)
    assert (policy.max_files, policy.max_bytes, policy.max_age_s, policy.min_keep) == (12, 4096, 86400.0, 3)

    # Runtime wires the configured policy into the store it creates.
    from skydive_agent.agent.runtime import SkyDiveRuntime

    app_cfg = AppConfig()
    app_cfg.context = ContextConfig(
        runs_dir=str(tmp_path / "runs"),
        persistent_desktop_memory=False,
        frame_retention_max_files=7,
        frame_retention_min_keep=2,
    )
    rt = SkyDiveRuntime(app_cfg, asr=MockASR())
    assert rt.history.frame_retention.max_files == 7
    assert rt.history.frame_retention.min_keep == 2
