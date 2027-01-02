"""Regression tests for clock-only recall windows across midnight in long-running sessions."""
from __future__ import annotations

from datetime import datetime
from pathlib import Path

from skydive_agent.context.history_store import HistoryStore, parse_recall_directive


def _store_with_midnight_entries(tmp_path: Path) -> HistoryStore:
    store = HistoryStore(tmp_path, session_id="midnight-recall")
    store.log_user_input("late night alpha", source="voice", ts=datetime(2026, 12, 23, 23, 55, 10).timestamp())
    store.log_user_input("late night beta", source="voice", ts=datetime(2026, 12, 23, 23, 58, 30).timestamp())
    store.log_user_input("after midnight gamma", source="voice", ts=datetime(2026, 12, 24, 0, 5, 0).timestamp())
    return store


def test_clock_only_range_before_midnight_resolves_to_previous_day(tmp_path: Path) -> None:
    store = _store_with_midnight_entries(tmp_path)
    res = store.recall_window("23:55:00", "23:59:00")
    joined = "\n".join(res.lines)
    assert res.total_matched_lines == 2
    assert "late night alpha" in joined and "late night beta" in joined
    assert "after midnight gamma" not in joined
    assert res.start_ts_str.startswith("2026-12-23 23:55:00")
    assert res.end_ts_str.startswith("2026-12-23 23:59:00")


def test_clock_only_range_can_cross_midnight(tmp_path: Path) -> None:
    store = _store_with_midnight_entries(tmp_path)
    res = store.recall_window("23:50", "00:10")
    joined = "\n".join(res.lines)
    assert res.total_matched_lines == 3
    assert "late night alpha" in joined and "late night beta" in joined and "after midnight gamma" in joined
    assert res.start_ts_str.startswith("2026-12-23 23:50:00")
    assert res.end_ts_str.startswith("2026-12-24 00:10")


def test_clock_only_start_without_end_uses_latest_occurrence_before_latest_entry(tmp_path: Path) -> None:
    store = _store_with_midnight_entries(tmp_path)
    res = store.recall_window("23:55:00")
    joined = "\n".join(res.lines)
    assert "late night alpha" in joined and "after midnight gamma" in joined
    assert res.start_ts_str.startswith("2026-12-23 23:55:00")
    assert res.end_ts_str.startswith("2026-12-24 00:05:00")


def test_recall_directive_cross_midnight_works_end_to_end(tmp_path: Path) -> None:
    store = _store_with_midnight_entries(tmp_path)
    req = parse_recall_directive("recall_history 23:50-00:10")
    assert req is not None
    res = store.recall_window(req["start"], req["end"], keyword=req["keyword"])
    assert res.total_matched_lines == 3


def test_same_clock_window_prefers_most_recent_day_with_matches(tmp_path: Path) -> None:
    store = HistoryStore(tmp_path, session_id="two-days")
    store.log_user_input("yesterday morning", source="voice", ts=datetime(2026, 12, 23, 8, 30, 0).timestamp())
    store.log_user_input("today morning", source="voice", ts=datetime(2026, 12, 24, 8, 30, 0).timestamp())
    store.log_user_input("today noon", source="voice", ts=datetime(2026, 12, 24, 12, 0, 0).timestamp())
    res = store.recall_window("08:00:00", "09:00:00")
    joined = "\n".join(res.lines)
    assert "today morning" in joined
    assert "yesterday morning" not in joined


def test_clock_only_window_finds_match_several_days_back_in_long_session(tmp_path: Path) -> None:
    store = HistoryStore(tmp_path, session_id="week-long")
    store.log_user_input("five days ago morning", source="voice", ts=datetime(2026, 12, 19, 8, 30, 0).timestamp())
    store.log_user_input("today noon", source="voice", ts=datetime(2026, 12, 24, 12, 0, 0).timestamp())
    res = store.recall_window("08:00:00", "09:00:00")
    assert res.total_matched_lines == 1
    assert "five days ago morning" in "\n".join(res.lines)
    assert res.start_ts_str.startswith("2026-12-19 08:00:00")


def test_clock_only_window_without_matches_stays_in_the_past_and_never_asserts(tmp_path: Path) -> None:
    store = _store_with_midnight_entries(tmp_path)
    res = store.recall_window("03:00:00", "04:00:00")
    assert res.total_matched_lines == 0
    assert res.start_ts_str <= res.end_ts_str
    # No future-dated window: the resolved range ends no later than the latest recorded entry.
    assert res.end_ts_str <= "2026-12-24 00:05:00"


def test_end_only_clock_window_no_longer_crashes(tmp_path: Path) -> None:
    store = _store_with_midnight_entries(tmp_path)
    res = store.recall_window(end="00:10")
    joined = "\n".join(res.lines)
    assert res.total_matched_lines == 3
    assert "late night alpha" in joined and "after midnight gamma" in joined


def test_explicit_dates_and_last_seconds_are_unchanged(tmp_path: Path) -> None:
    store = _store_with_midnight_entries(tmp_path)
    res = store.recall_window("2026-12-23 23:56:00", "2026-12-23 23:59:00")
    assert "late night beta" in "\n".join(res.lines)
    assert "late night alpha" not in "\n".join(res.lines)
    res_last = store.recall_window(last_seconds=300)
    assert "after midnight gamma" in "\n".join(res_last.lines)
    assert "late night alpha" not in "\n".join(res_last.lines)
